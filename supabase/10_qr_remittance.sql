-- =====================================================================
-- WackySmart: QR cash remittance (driver -> admin).
-- Run once in the Supabase SQL Editor, AFTER 01 and 02. Safe to run again.
--
-- How it works
--   1. Driver taps "Remit cash". start_remittance() adds up what the driver
--      still holds:
--        delivery cash = all payments the driver collected - all remittances
--        walk-in cash  = the driver's walk-in sales not yet confirmed
--      and makes a one-time code (10 characters, valid 15 minutes).
--      The phone shows it as a QR code.
--   2. Admin scans the QR (or types the code). lookup_remittance() shows the
--      driver, the amounts and the walk-in sales inside.
--   3. Admin counts the cash, enters it and confirms. confirm_remittance(),
--      in one locked step:
--        - confirms each walk-in sale in the bundle (oldest first), so they
--          show as Remitted / Confirmed in Walk-in Sales;
--        - records what is left as one row in `remittances` (delivery cash),
--          so Payments & Remittances balances update;
--        - marks the code as used. A code works only once.
--   Short cash: only walk-ins the cash FULLY covers are confirmed (oldest
--   first); the others stay waiting for the next remittance, so no money is
--   lost from the records. Nothing here can be edited or deleted.
-- =====================================================================

do $$
begin
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'walk_in_sales'
                    and column_name = 'confirmed_at') then
    raise exception 'Run supabase/02_walk_in_confirmation.sql first, then run this file again.';
  end if;
end $$;

create table if not exists public.remittance_requests (
  id              uuid primary key default gen_random_uuid(),
  code            text not null,
  driver_id       uuid not null references public.profiles(id),
  driver_name     text,
  delivery_amount numeric not null default 0 check (delivery_amount >= 0),
  walk_in_ids     bigint[] not null default '{}',
  walk_in_amount  numeric not null default 0 check (walk_in_amount >= 0),
  status          text not null default 'pending'
                  check (status in ('pending', 'confirmed', 'cancelled')),
  created_at      timestamptz not null default now(),
  expires_at      timestamptz not null,
  received_amount numeric,
  confirmed_at    timestamptz,
  confirmed_by    uuid,
  note            text
);
create unique index if not exists remittance_requests_pending_code
  on public.remittance_requests (code) where status = 'pending';
create index if not exists remittance_requests_driver_idx
  on public.remittance_requests (driver_id, created_at desc);

alter table public.remittances add column if not exists request_id uuid
  references public.remittance_requests(id);

-- Only the server functions below write here. Drivers see their own requests,
-- the admin sees all, but NOBODY can read the code with a normal select:
-- the admin only learns it by scanning the driver's phone.
alter table public.remittance_requests enable row level security;
drop policy if exists "driver or admin reads remittance requests" on public.remittance_requests;
create policy "driver or admin reads remittance requests" on public.remittance_requests
  for select to authenticated
  using (public.is_admin() or driver_id = auth.uid());
revoke all on public.remittance_requests from anon, authenticated;
grant select (id, driver_id, driver_name, delivery_amount, walk_in_ids, walk_in_amount, status,
              created_at, expires_at, received_amount, confirmed_at, confirmed_by, note)
  on public.remittance_requests to authenticated;

-- Removes spaces, dashes and the "WACKY-REMIT:" prefix; upper case.
create or replace function public.normalize_remit_code(p text) returns text
language sql immutable as $$
  select regexp_replace(upper(regexp_replace(coalesce(p, ''), '^\s*WACKY-REMIT:', '', 'i')),
                        '[^A-Z0-9]', '', 'g')
$$;

-- ---------------------------------------------------------------------
-- Driver: make (or reuse) a QR code for the cash they hold now.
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

  -- Same cash as an open code? Show that code again (reopening the screen).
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

  return json_build_object(
    'id', r.id, 'code', r.code, 'driver_name', r.driver_name,
    'delivery_amount', r.delivery_amount, 'walk_in_amount', r.walk_in_amount,
    'walk_in_count', cardinality(r.walk_in_ids),
    'total', r.delivery_amount + r.walk_in_amount, 'expires_at', r.expires_at,
    'seconds_left', greatest(0, floor(extract(epoch from r.expires_at - now())))::int);
end $$;

-- ---------------------------------------------------------------------
-- Admin: what is inside a scanned code (nothing is changed).
-- ---------------------------------------------------------------------
create or replace function public.lookup_remittance(p_code text)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_code  text := public.normalize_remit_code(p_code);
  r       public.remittance_requests;
  v_walks json;
  v_walk  numeric;
  v_n     integer;
  v_owed  numeric;
  v_deliv numeric;
begin
  if not public.is_admin() then
    raise exception 'Only the admin can receive remittances.';
  end if;
  select * into r from public.remittance_requests
   where code = v_code order by (status = 'pending') desc, created_at desc limit 1;
  if not found then
    raise exception 'QR code not found. Ask the driver to show the code again.';
  end if;

  -- Delivery cash still owed now (a manual "Receive" may have happened since the QR was made).
  select coalesce((select sum(collected_amount) from public.payments where driver_id = r.driver_id), 0)
       - coalesce((select sum(amount) from public.remittances where driver_id = r.driver_id), 0)
    into v_owed;
  v_deliv := case when r.status = 'pending'
                  then least(r.delivery_amount, greatest(round(v_owed, 2), 0))
                  else r.delivery_amount end;

  -- Walk-ins still waiting (one may have been confirmed by hand in the meantime).
  select coalesce(json_agg(json_build_object(
           'id', w.id, 'customer_name', coalesce(w.customer_name, 'Walk-in customer'),
           'gallons', w.gallons, 'collected', coalesce(w.collected_amount, w.amount),
           'sold_at', w.sold_at, 'area', w.area) order by w.sold_at), '[]'::json),
         coalesce(sum(coalesce(w.collected_amount, w.amount)), 0),
         count(*)
    into v_walks, v_walk, v_n
    from public.walk_in_sales w
   where w.id = any(r.walk_in_ids) and w.confirmed_at is null;

  return json_build_object(
    'id', r.id, 'code', r.code, 'driver_id', r.driver_id, 'driver_name', r.driver_name,
    'status', case when r.status = 'pending' and r.expires_at <= now() then 'expired' else r.status end,
    'created_at', r.created_at, 'expires_at', r.expires_at,
    'delivery_amount', v_deliv, 'walk_in_amount', v_walk, 'walk_in_count', v_n,
    'walk_ins', v_walks, 'total', v_deliv + v_walk,
    'received_amount', r.received_amount, 'confirmed_at', r.confirmed_at);
end $$;

-- ---------------------------------------------------------------------
-- Admin: cash counted -> confirm. One use per code.
-- ---------------------------------------------------------------------
create or replace function public.confirm_remittance(
  p_code text, p_received numeric, p_note text default null)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_code   text := public.normalize_remit_code(p_code);
  v_note   text := nullif(trim(p_note), '');
  r        public.remittance_requests;
  w        record;
  v_left   numeric;
  v_left_w integer := 0;
  v_walk   numeric := 0;
  v_n      integer := 0;
  v_rem_id uuid;
begin
  if not public.is_admin() then
    raise exception 'Only the admin can receive remittances.';
  end if;
  if p_received is null or p_received <= 0 then
    raise exception 'Enter the cash you received.';
  end if;

  select * into r from public.remittance_requests
   where code = v_code and status = 'pending'
   order by created_at desc limit 1
   for update;
  if not found then
    if exists (select 1 from public.remittance_requests where code = v_code and status = 'confirmed') then
      raise exception 'This QR code was already used.';
    end if;
    raise exception 'QR code not found or replaced by a newer one. Ask the driver to show the code again.';
  end if;
  if r.expires_at <= now() then
    raise exception 'This QR code has expired. Ask the driver to make a new one.';
  end if;

  v_left := round(p_received, 2);
  perform set_config('app.via_rpc', 'on', true);

  -- 1. Walk-in sales in the bundle, oldest first, only while the cash covers
  --    the WHOLE sale. A sale not covered stays waiting (still owed).
  for w in
    select id, coalesce(collected_amount, amount) as due
      from public.walk_in_sales
     where id = any(r.walk_in_ids) and confirmed_at is null
     order by sold_at, id
     for update
  loop
    if w.due > v_left + 0.005 then
      v_left_w := v_left_w + 1;
      continue;
    end if;
    update public.walk_in_sales
       set remitted_amount = w.due,
           confirmed_at    = now(),
           confirmed_by    = auth.uid(),
           confirm_note    = 'QR remittance ' || r.code || coalesce(' · ' || v_note, '')
     where id = w.id;
    v_left := v_left - w.due;
    v_walk := v_walk + w.due;
    v_n := v_n + 1;
  end loop;

  -- 2. The rest is delivery cash.
  if v_left > 0 then
    insert into public.remittances(driver_id, driver_name, amount, note, request_id)
    values (r.driver_id, r.driver_name, v_left,
            'QR remittance ' || r.code || coalesce(' · ' || v_note, ''), r.id)
    returning id into v_rem_id;
  end if;

  update public.remittance_requests
     set status = 'confirmed', received_amount = round(p_received, 2),
         confirmed_at = now(), confirmed_by = auth.uid(), note = v_note
   where id = r.id;

  perform set_config('app.via_rpc', 'off', true);
  return json_build_object(
    'id', r.id, 'driver_name', r.driver_name, 'received', round(p_received, 2),
    'walk_in_confirmed', v_n, 'walk_in_amount', v_walk, 'walk_in_still_waiting', v_left_w,
    'delivery_amount', greatest(v_left, 0), 'remittance_id', v_rem_id);
end $$;

revoke all on function public.start_remittance() from public, anon;
revoke all on function public.lookup_remittance(text) from public, anon;
revoke all on function public.confirm_remittance(text, numeric, text) from public, anon;
grant execute on function public.start_remittance() to authenticated;
grant execute on function public.lookup_remittance(text) to authenticated;
grant execute on function public.confirm_remittance(text, numeric, text) to authenticated;
