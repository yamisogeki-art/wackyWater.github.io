-- =====================================================================
-- WackySmart / Wacky Water - database update
-- Run ONCE in the Supabase SQL editor, top to bottom, BEFORE installing
-- the updated app. Safe to re-run: every step checks before it changes.
--
-- What it does
--   0. Helpers: is_admin()/is_driver() read profiles.role, settings, service areas
--   1. Cleans data: one spelling per status, fixed barangay names
--   2. New columns + status constraint
--   3. Guards: customers/drivers can no longer change prices, roles or
--      other people's rows from the app (works on top of your RLS)
--   4. RPCs the app now calls: create_order, complete_delivery,
--      record_payment, cancel_my_order, update_my_profile, submit_today_batch
--   5. Payments module (payments, remittances, damaged_gallons, walk_in_sales)
--   6. daily_sales view = the single source for charts and the forecast model
--   7. Forecast tables (is_primary, area_forecasts, forecast_summaries, model_metrics)
--
-- IMPORTANT
--   * If you already ran the old payments_schema.sql, drop its EMPTY tables
--     first (payments, remittances, damaged_gallons) and the view it tried to
--     create. Its is_admin() read the JWT and returned false for everyone;
--     this file replaces it.
--   * The Edge Functions (create-driver, OTP) must use the service_role key.
--     Steps below enable RLS with no client policies on the OTP/log tables.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 0. Helpers
-- ---------------------------------------------------------------------
create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and role = 'admin')
$$;

create or replace function public.is_driver() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and role = 'driver')
$$;

-- Reads a number from app_settings whatever type the value column has
-- (numeric, text or jsonb).
create or replace function public.setting_num(p_key text, p_default numeric)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(
    (select nullif(trim(both '"' from value::text), '')::numeric
       from public.app_settings where key = p_key limit 1),
    p_default)
$$;

-- Default prices (only inserted when the key is missing).
do $$
declare
  v_type text;
  k text;
  v numeric;
begin
  select format_type(a.atttypid, a.atttypmod) into v_type
    from pg_attribute a
   where a.attrelid = 'public.app_settings'::regclass and a.attname = 'value';
  for k, v in select * from (values
      ('price_per_gallon', 20::numeric),
      ('delivery_tier_base', 5::numeric),     -- Tungawan
      ('delivery_tier_rt_lim', 10::numeric),  -- R.T. Lim
      ('delivery_tier_ipil', 15::numeric),    -- Ipil
      ('max_gallons_per_order', 50::numeric),
      ('daily_target_gallons', 300::numeric)) s(key, val)
  loop
    if not exists (select 1 from public.app_settings where key = k) then
      execute format('insert into public.app_settings(key, value) values (%L, %s)',
        k, case when v_type in ('json', 'jsonb') then format('to_jsonb(%s::numeric)', v)
                when v_type = 'text' then quote_literal(v::text)
                else v::text end);
    end if;
  end loop;
end $$;

-- Serviceable barangays (same list as lib/constants/service_areas.dart).
create table if not exists public.service_areas (
  area         text primary key,     -- "<Barangay>, <Municipality>"
  municipality text not null
);
alter table public.service_areas enable row level security;
drop policy if exists "anyone signed in reads service areas" on public.service_areas;
create policy "anyone signed in reads service areas" on public.service_areas
  for select to authenticated using (true);

insert into public.service_areas(area, municipality)
select b || ', ' || m, m from (values
  ('Baluran','Tungawan'),('Batungan','Tungawan'),('Cayamcam','Tungawan'),('Datu Tumanggong','Tungawan'),
  ('Gaycon','Tungawan'),('Langon','Tungawan'),('Libertad (Poblacion)','Tungawan'),('Linguisan','Tungawan'),
  ('Little Margos','Tungawan'),('Loboc','Tungawan'),('Looc-labuan','Tungawan'),('Lower Tungawan','Tungawan'),
  ('Masao','Tungawan'),('San Isidro','Tungawan'),('San Pedro','Tungawan'),('San Vicente','Tungawan'),
  ('Santo Niño','Tungawan'),('Sisay','Tungawan'),('Taglibas','Tungawan'),('Tigbanuang','Tungawan'),
  ('Tigbucay','Tungawan'),('Tigpalay','Tungawan'),('Timbabauan','Tungawan'),('Tobu-Tubo','Tungawan'),
  ('Upper Tungawan','Tungawan'),
  ('Pres. Roxas (Poblacion)','R.T. Lim'),('Don Perfecto','R.T. Lim'),('Katipunan','R.T. Lim'),
  ('Ali Alsree','R.T. Lim'),('San Fernandino','R.T. Lim'),('Malubal','R.T. Lim'),('Santo Rosario','R.T. Lim'),
  ('Silingan','R.T. Lim'),('Surabay','R.T. Lim'),('San Antonio','R.T. Lim'),('Siawang','R.T. Lim'),
  ('Magsaysay','R.T. Lim'),
  ('Poblacion','Ipil'),('Ipil Heights','Ipil'),('Lower Ipil Heights','Ipil'),('Doña Josefa','Ipil'),
  ('Don Andres','Ipil'),('Bangkerohan','Ipil'),('Bacalan','Ipil'),('Bulu-an','Ipil'),('Caparan','Ipil'),
  ('Makilas','Ipil'),('Lower Taway','Ipil'),('Labi','Ipil')
) s(b, m)
on conflict (area) do nothing;

-- Delivery fee per gallon for an area, by town (the single fee rule).
create or replace function public.area_fee_per_gallon(p_area text)
returns numeric language plpgsql stable security definer set search_path = public as $$
declare
  v_town text := lower(trim(split_part(coalesce(p_area, ''), ',', -1)));
begin
  if v_town = 'ipil' then
    return public.setting_num('delivery_tier_ipil', 15);
  elsif v_town in ('r.t. lim', 'rt lim', 'roseller t. lim', 'roseller lim') then
    return public.setting_num('delivery_tier_rt_lim', 10);
  else
    return public.setting_num('delivery_tier_base', 5);
  end if;
end $$;

-- ---------------------------------------------------------------------
-- 1. Data clean-up
-- ---------------------------------------------------------------------
-- One spelling per status (the driver app used to write 'Completed'/'Canceled').
update public.delivery_requests set status = case lower(trim(status))
    when 'completed' then 'delivered'
    when 'canceled'  then 'cancelled'
    else lower(trim(status)) end
 where status is distinct from case lower(trim(status))
    when 'completed' then 'delivered'
    when 'canceled'  then 'cancelled'
    else lower(trim(status)) end;

-- Barangay spellings fixed in service_areas.dart.
update public.customer_addresses   set area = 'Labi, Ipil'    where area = 'labi, Ipil';
update public.customer_addresses   set area = 'Bulu-an, Ipil' where area = 'Buluan(Bulu-an), Ipil';
update public.delivery_requests    set area = 'Labi, Ipil'    where area = 'labi, Ipil';
update public.delivery_requests    set area = 'Bulu-an, Ipil' where area = 'Buluan(Bulu-an), Ipil';
update public.customer_transactions set area = 'Labi, Ipil'   where area = 'labi, Ipil';
update public.customer_transactions set area = 'Bulu-an, Ipil' where area = 'Buluan(Bulu-an), Ipil';

-- ---------------------------------------------------------------------
-- 2. Columns and constraints
-- ---------------------------------------------------------------------
alter table public.delivery_requests add column if not exists cancel_reason text;
alter table public.delivery_requests add column if not exists cancelled_at timestamptz;
alter table public.delivery_requests add column if not exists delivered_lat double precision;
alter table public.delivery_requests add column if not exists delivered_lng double precision;
alter table public.delivery_requests alter column status set default 'pending';

alter table public.delivery_requests drop constraint if exists delivery_requests_status_chk;
alter table public.delivery_requests add constraint delivery_requests_status_chk
  check (status in ('pending', 'assigned', 'in_transit', 'delivered', 'cancelled'));

-- Drivers are deactivated instead of deleted, so their sales history stays.
alter table public.profiles add column if not exists is_active boolean not null default true;

alter table public.emergency_reports alter column driver_id set default auth.uid();
alter table public.announcements     alter column created_by set default auth.uid();

-- One sale per delivered order. Created only when there are no duplicates;
-- otherwise a notice tells you how to find them.
do $$
begin
  if exists (select delivery_request_id from public.customer_transactions
              where delivery_request_id is not null
              group by delivery_request_id having count(*) > 1) then
    raise notice 'Duplicate sales found. Review them with: select delivery_request_id, count(*) from customer_transactions where delivery_request_id is not null group by 1 having count(*) > 1; then delete the extra rows and re-run this file.';
  else
    create unique index if not exists customer_transactions_one_per_order
      on public.customer_transactions (delivery_request_id)
      where delivery_request_id is not null;
  end if;
end $$;

-- Driver positions are stamped by the server, not the phone's clock.
create or replace function public.driver_locations_stamp() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists driver_locations_stamp on public.driver_locations;
create trigger driver_locations_stamp before insert or update on public.driver_locations
  for each row execute function public.driver_locations_stamp();

-- Tables only the Edge Functions (service_role) should touch.
alter table public.email_otps            enable row level security;
alter table public.registration_attempts enable row level security;
alter table public.password_reset_logs   enable row level security;

-- ---------------------------------------------------------------------
-- 3. Guards (triggers). They run for every client write, whatever your
--    RLS policies say. Admins and the service role (auth.uid() is null)
--    are not restricted. RPCs below set app.via_rpc for their own writes.
-- ---------------------------------------------------------------------
create or replace function public.via_rpc() returns boolean
language sql stable as $$
  select coalesce(current_setting('app.via_rpc', true), '') = 'on'
$$;

-- Nobody can give themselves another role.
create or replace function public.profiles_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or public.is_admin() then
    return new;
  end if;
  if tg_op = 'INSERT' then
    if new.id is distinct from auth.uid() or coalesce(new.role, 'customer') <> 'customer' then
      raise exception 'You can only create your own customer profile.';
    end if;
  elsif new.role is distinct from old.role or new.id is distinct from old.id
        or new.is_active is distinct from old.is_active then
    raise exception 'Your account role cannot be changed from the app.';
  end if;
  return new;
end $$;
drop trigger if exists profiles_guard on public.profiles;
create trigger profiles_guard before insert or update on public.profiles
  for each row execute function public.profiles_guard();

-- Orders: created only through create_order(); prices never change from the app.
create or replace function public.delivery_requests_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or public.is_admin() or public.via_rpc() then
    return new;
  end if;

  if tg_op = 'INSERT' then
    raise exception 'Place orders through the app (create_order).';
  end if;

  if new.total_amount       is distinct from old.total_amount
     or new.delivery_fee      is distinct from old.delivery_fee
     or new.gallons_requested is distinct from old.gallons_requested
     or new.customer_id       is distinct from old.customer_id
     or new.address_id        is distinct from old.address_id
     or new.driver_id         is distinct from old.driver_id then
    raise exception 'Order details can only be changed by the admin.';
  end if;

  if new.status is distinct from old.status then
    if old.driver_id = auth.uid() then
      if not ((old.status = 'assigned' and new.status = 'in_transit')
           or (old.status in ('assigned', 'in_transit') and new.status = 'cancelled')) then
        raise exception 'Status change % -> % is not allowed.', old.status, new.status;
      end if;
    else
      raise exception 'Use cancel_my_order() to cancel an order.';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists delivery_requests_guard on public.delivery_requests;
create trigger delivery_requests_guard before insert or update on public.delivery_requests
  for each row execute function public.delivery_requests_guard();

-- Admins assign orders straight from the app (Delivery Requests screen).
drop policy if exists "admins manage delivery requests" on public.delivery_requests;
create policy "admins manage delivery requests" on public.delivery_requests
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Sales: written only by complete_delivery()/submit_today_batch() or the admin.
create or replace function public.customer_transactions_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or public.is_admin() or public.via_rpc() then
    return coalesce(new, old);
  end if;
  raise exception 'Sales records can only be changed by the admin.';
end $$;
drop trigger if exists customer_transactions_guard on public.customer_transactions;
create trigger customer_transactions_guard before insert or update or delete on public.customer_transactions
  for each row execute function public.customer_transactions_guard();

-- ---------------------------------------------------------------------
-- 4. RPCs called by the app
-- ---------------------------------------------------------------------

-- 4a. Customer places an order. Price, fee and name are set here, not on the phone.
create or replace function public.create_order(
  p_address_id text,
  p_gallons    integer,
  p_order_type text default 'refill',
  p_notes      text default null
) returns public.delivery_requests
language plpgsql security definer set search_path = public as $$
declare
  v_addr  public.customer_addresses;
  v_name  text;
  v_max   integer := public.setting_num('max_gallons_per_order', 50)::int;
  v_price numeric := public.setting_num('price_per_gallon', 20);
  v_fee   numeric;
  v_row   public.delivery_requests;
begin
  if auth.uid() is null then
    raise exception 'Please sign in first.';
  end if;
  if p_gallons is null or p_gallons < 1 or p_gallons > v_max then
    raise exception 'Order between 1 and % gallons.', v_max;
  end if;
  if p_order_type not in ('refill', 'exchange') then
    raise exception 'Unknown order type.';
  end if;

  select * into v_addr from public.customer_addresses
   where id::text = p_address_id and customer_id = auth.uid();
  if not found then
    raise exception 'Delivery address not found.';
  end if;
  if not exists (select 1 from public.service_areas where area = v_addr.area) then
    raise exception 'Sorry, % is outside our delivery area.', coalesce(v_addr.area, 'this address');
  end if;

  select full_name into v_name from public.profiles where id = auth.uid();
  v_fee := public.area_fee_per_gallon(v_addr.area);

  perform set_config('app.via_rpc', 'on', true);
  insert into public.delivery_requests(
    customer_id, address_id, gallons_requested, status, water_type, order_type,
    notes, delivery_fee, total_amount, customer_name, area, requested_at)
  values (
    auth.uid(), v_addr.id, p_gallons, 'pending', 'purified', p_order_type,
    nullif(trim(p_notes), ''), p_gallons * v_fee, p_gallons * (v_price + v_fee),
    v_name, v_addr.area, now())
  returning * into v_row;
  perform set_config('app.via_rpc', 'off', true);
  return v_row;
end $$;

-- 4b. Customer cancels a still-pending order.
create or replace function public.cancel_my_order(p_order_id text, p_reason text)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  perform set_config('app.via_rpc', 'on', true);
  update public.delivery_requests
     set status = 'cancelled', cancel_reason = nullif(trim(p_reason), ''), cancelled_at = now()
   where id::text = p_order_id and customer_id = auth.uid() and status = 'pending';
  perform set_config('app.via_rpc', 'off', true);
  return found;
end $$;

-- 4c. Anyone edits their own name / phone (never the role).
create or replace function public.update_my_profile(p_full_name text default null, p_phone text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then
    raise exception 'Please sign in first.';
  end if;
  if p_phone is not null and p_phone <> '' and p_phone !~ '^(09[0-9]{9}|\+639[0-9]{9})$' then
    raise exception 'Enter a mobile number like 09171234567.';
  end if;
  update public.profiles
     set full_name = coalesce(nullif(trim(p_full_name), ''), full_name),
         phone     = case when p_phone is null then phone else nullif(trim(p_phone), '') end
   where id = auth.uid();
end $$;

-- 4d. Driver completes a delivery: one call marks it delivered, records the
--     sale at the price the customer was charged and (if cash was received)
--     the payment.
create or replace function public.complete_delivery(
  p_order_id       text,
  p_proof_path     text,
  p_order_type     text default null,
  p_lat            double precision default null,
  p_lng            double precision default null,
  p_cash_collected boolean default true
) returns json
language plpgsql security definer set search_path = public as $$
declare
  o        public.delivery_requests;
  v_driver uuid;
  v_dname  text;
  v_gal    numeric;
  v_fee    numeric;
  v_total  numeric;
  v_today  date := (now() at time zone 'Asia/Manila')::date;
begin
  select * into o from public.delivery_requests where id::text = p_order_id for update;
  if not found then
    raise exception 'Order not found.';
  end if;
  if not (public.is_admin() or o.driver_id = auth.uid()) then
    raise exception 'This order is not assigned to you.';
  end if;
  if o.status not in ('assigned', 'in_transit') then
    raise exception 'This order is already %.', o.status;
  end if;
  if coalesce(trim(p_proof_path), '') = '' then
    raise exception 'A proof-of-delivery photo is required.';
  end if;

  v_driver := coalesce(o.driver_id, auth.uid());
  select full_name into v_dname from public.profiles where id = v_driver;
  v_gal   := greatest(coalesce(o.gallons_requested, 0), 0);
  v_fee   := coalesce(o.delivery_fee, v_gal * public.area_fee_per_gallon(o.area));
  v_total := coalesce(o.total_amount, v_gal * public.setting_num('price_per_gallon', 20) + v_fee);

  perform set_config('app.via_rpc', 'on', true);

  update public.delivery_requests
     set status = 'delivered', delivered_at = now(), proof_photo_path = p_proof_path,
         order_type = coalesce(p_order_type, order_type),
         delivered_lat = p_lat, delivered_lng = p_lng,
         driver_name = coalesce(driver_name, v_dname)
   where id = o.id;

  insert into public.customer_transactions(
    customer_id, delivery_request_id, transaction_date, gallons, price_per_gallon,
    delivery_fee_per_gallon, total_amount, amount, amount_paid, status, water_type,
    order_type, driver_id, driver_name, customer_name, area, location, source_type,
    payment_method, proof_photo_path, batch_status)
  values (
    o.customer_id, o.id, v_today, v_gal,
    case when v_gal > 0 then (v_total - v_fee) / v_gal else 0 end,
    case when v_gal > 0 then v_fee / v_gal else 0 end,
    v_total, v_total, case when p_cash_collected then v_total else 0 end,
    case when p_cash_collected then 'paid' else 'unpaid' end,
    coalesce(o.water_type, 'purified'), coalesce(p_order_type, o.order_type, 'refill'),
    v_driver, v_dname, o.customer_name, o.area, o.area, 'assigned_delivery',
    'cod', p_proof_path, 'ready_to_submit')
  on conflict (delivery_request_id) where delivery_request_id is not null do nothing;

  if p_cash_collected then
    insert into public.payments(order_id, customer_id, customer_name, gallons,
                                expected_amount, collected_amount, driver_id, driver_name)
    values (o.id, o.customer_id, o.customer_name, v_gal, v_total, v_total, v_driver, v_dname)
    on conflict (order_id) do nothing;
  end if;

  perform set_config('app.via_rpc', 'off', true);
  return json_build_object('order_id', o.id, 'gallons', v_gal, 'delivery_fee', v_fee,
                           'total_amount', v_total, 'paid', p_cash_collected);
end $$;

-- 4e. Driver records the cash for a delivered order that was not paid at handover.
create or replace function public.record_payment(p_order_id text, p_collected numeric default null)
returns json language plpgsql security definer set search_path = public as $$
declare
  o       public.delivery_requests;
  v_dname text;
  v_amt   numeric;
begin
  select * into o from public.delivery_requests where id::text = p_order_id;
  if not found then
    raise exception 'Order not found.';
  end if;
  if not (public.is_admin() or o.driver_id = auth.uid()) then
    raise exception 'This order is not assigned to you.';
  end if;
  if o.status <> 'delivered' then
    raise exception 'Only delivered orders can be paid.';
  end if;
  v_amt := coalesce(p_collected, o.total_amount, 0);
  if v_amt < 0 then
    raise exception 'Amount cannot be negative.';
  end if;
  select full_name into v_dname from public.profiles where id = o.driver_id;

  perform set_config('app.via_rpc', 'on', true);
  insert into public.payments(order_id, customer_id, customer_name, gallons,
                              expected_amount, collected_amount, driver_id, driver_name)
  values (o.id, o.customer_id, o.customer_name, o.gallons_requested,
          coalesce(o.total_amount, v_amt), v_amt, o.driver_id, v_dname);
  update public.customer_transactions
     set amount_paid = v_amt, status = case when v_amt >= coalesce(total_amount, 0) then 'paid' else 'unpaid' end
   where delivery_request_id = o.id;
  perform set_config('app.via_rpc', 'off', true);
  return json_build_object('order_id', o.id, 'collected', v_amt);
end $$;

-- 4f. Driver submits today's sales; submitted rows are then locked.
create or replace function public.submit_today_batch()
returns integer language plpgsql security definer set search_path = public as $$
declare
  n integer;
begin
  perform set_config('app.via_rpc', 'on', true);
  update public.customer_transactions
     set batch_status = 'submitted', submitted_at = now()
   where driver_id = auth.uid()
     and batch_status is distinct from 'submitted'
     and transaction_date::date = (now() at time zone 'Asia/Manila')::date;
  get diagnostics n = row_count;
  perform set_config('app.via_rpc', 'off', true);
  return n;
end $$;

grant execute on function public.create_order(text, integer, text, text) to authenticated;
grant execute on function public.cancel_my_order(text, text) to authenticated;
grant execute on function public.update_my_profile(text, text) to authenticated;
grant execute on function public.complete_delivery(text, text, text, double precision, double precision, boolean) to authenticated;
grant execute on function public.record_payment(text, numeric) to authenticated;
grant execute on function public.submit_today_batch() to authenticated;

-- ---------------------------------------------------------------------
-- 5. Payments module (fixed version of payments_schema.sql)
-- ---------------------------------------------------------------------
create or replace function public.forbid_change() returns trigger
language plpgsql as $$
begin
  raise exception '% records are append-only and cannot be %d', tg_table_name, lower(tg_op);
end $$;

-- payments.order_id gets the same type as delivery_requests.id (bigint or uuid).
do $$
declare
  v_id_type text;
begin
  select format_type(a.atttypid, a.atttypmod) into v_id_type
    from pg_attribute a
   where a.attrelid = 'public.delivery_requests'::regclass and a.attname = 'id';

  execute format($f$
    create table if not exists public.payments (
      id               uuid primary key default gen_random_uuid(),
      order_id         %1$s not null unique references public.delivery_requests(id),
      customer_id      uuid,
      customer_name    text,
      gallons          numeric,
      expected_amount  numeric not null check (expected_amount >= 0),
      collected_amount numeric not null check (collected_amount >= 0),
      driver_id        uuid,
      driver_name      text,
      collected_at     timestamptz not null default now()
    )$f$, v_id_type);

  execute format($f$
    create table if not exists public.damaged_gallons (
      id            uuid primary key default gen_random_uuid(),
      customer_id   uuid not null references public.profiles(id),
      customer_name text,
      order_id      %1$s references public.delivery_requests(id),
      quantity      integer not null check (quantity > 0),
      reason        text not null,
      note          text,
      reported_by   uuid default auth.uid(),
      reported_at   timestamptz not null default now()
    )$f$, v_id_type);
end $$;

create or replace function public.payments_before_insert() returns trigger
language plpgsql as $$
begin
  new.collected_at := now();
  return new;
end $$;
drop trigger if exists payments_set_server_fields on public.payments;
create trigger payments_set_server_fields before insert on public.payments
  for each row execute function public.payments_before_insert();
drop trigger if exists payments_no_change on public.payments;
create trigger payments_no_change before update or delete on public.payments
  for each row execute function public.forbid_change();

alter table public.payments enable row level security;
drop policy if exists "admin reads all payments" on public.payments;
drop policy if exists "driver reads own payments" on public.payments;
drop policy if exists "driver or admin records a payment" on public.payments;
create policy "admin reads all payments" on public.payments for select to authenticated
  using (public.is_admin());
create policy "driver reads own payments" on public.payments for select to authenticated
  using (driver_id = auth.uid());
-- No insert policy: payments are written only by complete_delivery()/record_payment().

create table if not exists public.remittances (
  id          uuid primary key default gen_random_uuid(),
  driver_id   uuid not null references public.profiles(id),
  driver_name text,
  amount      numeric not null check (amount > 0),
  remitted_at timestamptz not null default now(),
  received_by uuid default auth.uid(),
  note        text
);
create or replace function public.remittances_before_insert() returns trigger
language plpgsql as $$
begin
  new.remitted_at := now();
  if auth.uid() is not null then new.received_by := auth.uid(); end if;
  return new;
end $$;
drop trigger if exists remittances_set_server_fields on public.remittances;
create trigger remittances_set_server_fields before insert on public.remittances
  for each row execute function public.remittances_before_insert();
drop trigger if exists remittances_no_change on public.remittances;
create trigger remittances_no_change before update or delete on public.remittances
  for each row execute function public.forbid_change();

alter table public.remittances enable row level security;
drop policy if exists "admin reads all remittances" on public.remittances;
drop policy if exists "driver reads own remittances" on public.remittances;
drop policy if exists "only admin records a remittance" on public.remittances;
create policy "admin reads all remittances" on public.remittances for select to authenticated
  using (public.is_admin());
create policy "driver reads own remittances" on public.remittances for select to authenticated
  using (driver_id = auth.uid());
create policy "only admin records a remittance" on public.remittances for insert to authenticated
  with check (public.is_admin());

create index if not exists damaged_gallons_customer_idx on public.damaged_gallons (customer_id);
alter table public.damaged_gallons enable row level security;
drop policy if exists "admin reads all damaged records" on public.damaged_gallons;
drop policy if exists "driver reads own damaged records" on public.damaged_gallons;
drop policy if exists "driver or admin records damage" on public.damaged_gallons;
drop policy if exists "admin may correct a wrong entry" on public.damaged_gallons;
create policy "admin reads all damaged records" on public.damaged_gallons for select to authenticated
  using (public.is_admin());
create policy "driver reads own damaged records" on public.damaged_gallons for select to authenticated
  using (reported_by = auth.uid());
create policy "driver or admin records damage" on public.damaged_gallons for insert to authenticated
  with check (public.is_driver() or public.is_admin());
create policy "admin may correct a wrong entry" on public.damaged_gallons for delete to authenticated
  using (public.is_admin());

-- Walk-in sales (customer buys at the station or from the driver on the road).
create table if not exists public.walk_in_sales (
  id            bigint generated always as identity primary key,
  customer_name text,
  gallons       numeric not null check (gallons > 0),
  amount        numeric,
  sold_at       timestamptz not null default now(),
  created_by    uuid default auth.uid()
);
alter table public.walk_in_sales add column if not exists area text;
alter table public.walk_in_sales add column if not exists order_type text default 'refill';
create index if not exists walk_in_sales_sold_at_idx on public.walk_in_sales (sold_at);

create or replace function public.walk_in_before_insert() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null then new.created_by := auth.uid(); end if;
  if new.sold_at > now() + interval '5 minutes' then
    raise exception 'A sale cannot be dated in the future.';
  end if;
  if new.sold_at < now() - interval '2 days' and not public.is_admin() then
    raise exception 'Only the admin can record sales older than 2 days.';
  end if;
  new.area := coalesce(nullif(trim(new.area), ''), 'Libertad (Poblacion), Tungawan');
  if new.amount is null then
    new.amount := new.gallons * public.setting_num('price_per_gallon', 20);
  end if;
  return new;
end $$;
drop trigger if exists walk_in_before_insert on public.walk_in_sales;
create trigger walk_in_before_insert before insert on public.walk_in_sales
  for each row execute function public.walk_in_before_insert();

alter table public.walk_in_sales enable row level security;
drop policy if exists "authenticated can read and write walk-in sales" on public.walk_in_sales;
drop policy if exists "staff read walk-in sales" on public.walk_in_sales;
drop policy if exists "staff record walk-in sales" on public.walk_in_sales;
drop policy if exists "admin deletes walk-in sales" on public.walk_in_sales;
create policy "staff read walk-in sales" on public.walk_in_sales for select to authenticated
  using (public.is_admin() or created_by = auth.uid());
create policy "staff record walk-in sales" on public.walk_in_sales for insert to authenticated
  with check (public.is_admin() or public.is_driver());
create policy "admin deletes walk-in sales" on public.walk_in_sales for delete to authenticated
  using (public.is_admin());

-- Ledger for the Transactions screen (renamed from "daily_transactions",
-- which is already your daily totals table).
create or replace view public.transactions_ledger with (security_invoker = true) as
  select 'walk_in'::text as txn_type, id::text as txn_id, sold_at as occurred_at,
         coalesce(customer_name, 'Walk-in customer') as customer_name,
         gallons, amount as expected_amount, amount as collected_amount
    from public.walk_in_sales
  union all
  select 'delivery'::text, order_id::text, collected_at, customer_name,
         gallons, expected_amount, collected_amount
    from public.payments;

-- ---------------------------------------------------------------------
-- 6. daily_sales: every gallon sold, one row per sale.
--    The app's charts and the Python forecast both read this view.
--    channel: delivery | walk_in | manual_log
--    gallon_logs = historical / offline records typed in by the admin.
--    Do not also type app deliveries into gallon_logs, or they count twice.
-- ---------------------------------------------------------------------
create or replace view public.daily_sales with (security_invoker = true) as
  select ct.transaction_date::date as sale_date,
         coalesce(ct.area, ct.location) as area,
         ct.gallons::numeric as gallons,
         case when ct.source_type = 'walk_in' then 'walk_in' else 'delivery' end as channel
    from public.customer_transactions ct
   where ct.gallons is not null
  union all
  select (w.sold_at at time zone 'Asia/Manila')::date, w.area, w.gallons, 'walk_in'
    from public.walk_in_sales w
  union all
  select g.log_date::date, g.area, g.gallons::numeric, 'manual_log'
    from public.gallon_logs g
   where g.gallons is not null;

-- One row per day (the app reads this; daily_sales itself can exceed the
-- 1,000-row API limit).
create or replace view public.daily_sales_totals with (security_invoker = true) as
  select sale_date,
         sum(gallons) as gallons,
         sum(gallons) filter (where channel = 'delivery') as delivery_gallons,
         sum(gallons) filter (where channel = 'walk_in') as walk_in_gallons,
         sum(gallons) filter (where channel = 'manual_log') as manual_gallons
    from public.daily_sales
   group by sale_date;

-- Last delivery per barangay (used by the delivery schedule).
create or replace view public.area_last_delivery with (security_invoker = true) as
  select area, max(sale_date) as last_delivery_date
    from public.daily_sales
   where channel <> 'walk_in' and area is not null and gallons > 0
   group by area;

-- ---------------------------------------------------------------------
-- 7. Forecast tables written by forecasting/wacky_forecast.py
-- ---------------------------------------------------------------------
alter table public.forecasts add column if not exists is_primary boolean not null default false;
do $$
begin
  if not exists (select 1 from pg_indexes where schemaname = 'public'
                  and indexname = 'forecasts_date_model_uidx') then
    create unique index forecasts_date_model_uidx on public.forecasts (forecast_date, model_version);
  end if;
exception when unique_violation then
  raise notice 'forecasts has duplicate (forecast_date, model_version) rows; remove them, then re-run.';
end $$;

create table if not exists public.area_forecasts (
  forecast_date date, area text, predicted_gallons numeric, model_version text,
  is_primary boolean, created_at timestamptz,
  primary key (forecast_date, area, model_version));

create table if not exists public.forecast_summaries (
  run_date date, period text, start_date date, end_date date,
  predicted_gallons numeric, low_gallons numeric, high_gallons numeric,
  known_orders_gallons numeric, model_version text, is_primary boolean, created_at timestamptz,
  primary key (run_date, period, model_version));

create table if not exists public.model_metrics (
  run_at timestamptz not null default now(),
  model_version text not null,
  scope text not null,          -- 'daily_total' | 'per_barangay' | horizon bucket name
  mae numeric, rmse numeric, mape numeric, wape numeric, n integer,
  primary key (run_at, model_version, scope));

alter table public.area_forecasts     enable row level security;
alter table public.forecast_summaries enable row level security;
alter table public.model_metrics      enable row level security;
drop policy if exists "admin reads area forecasts" on public.area_forecasts;
drop policy if exists "admin reads forecast summaries" on public.forecast_summaries;
drop policy if exists "admin reads model metrics" on public.model_metrics;
create policy "admin reads area forecasts" on public.area_forecasts for select to authenticated using (public.is_admin());
create policy "admin reads forecast summaries" on public.forecast_summaries for select to authenticated using (public.is_admin());
create policy "admin reads model metrics" on public.model_metrics for select to authenticated using (public.is_admin());

-- Done.
