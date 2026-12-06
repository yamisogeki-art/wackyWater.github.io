-- =====================================================================
-- WackySmart: walk-in sales are recorded by DRIVERS only and CONFIRMED
-- by the admin. Run once in the Supabase SQL Editor, after
-- 01_wackysmart_update.sql. Safe to run again.
--
--   Expected  = gallons x water price (set by the server, nobody types it)
--   Collected = what the driver says the customer paid
--   Remitted  = what the admin actually received from the driver
--   Confirm   = admin locks the record; it can never be changed or deleted
-- =====================================================================

alter table public.walk_in_sales add column if not exists collected_amount numeric;
alter table public.walk_in_sales add column if not exists remitted_amount  numeric;
alter table public.walk_in_sales add column if not exists confirmed_at     timestamptz;
alter table public.walk_in_sales add column if not exists confirmed_by     uuid;
alter table public.walk_in_sales add column if not exists confirm_note     text;

-- Old rows: what was recorded was what was collected.
update public.walk_in_sales set collected_amount = amount where collected_amount is null;

-- New sales: the server sets the expected amount; the driver only reports
-- what was collected (defaults to the expected amount).
create or replace function public.walk_in_before_insert() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null then new.created_by := auth.uid(); end if;
  if new.sold_at is null then new.sold_at := now(); end if;
  if new.sold_at > now() + interval '5 minutes' then
    raise exception 'A sale cannot be dated in the future.';
  end if;
  if new.sold_at < now() - interval '2 days' and auth.uid() is not null then
    raise exception 'Sales older than 2 days cannot be recorded.';
  end if;
  if new.collected_amount is not null and new.collected_amount < 0 then
    raise exception 'Collected amount cannot be negative.';
  end if;
  new.area := coalesce(nullif(trim(new.area), ''), 'Libertad (Poblacion), Tungawan');
  new.amount := new.gallons * public.setting_num('price_per_gallon', 20);   -- expected
  new.collected_amount := coalesce(new.collected_amount, new.amount);
  new.remitted_amount := null;
  new.confirmed_at := null;
  new.confirmed_by := null;
  new.confirm_note := null;
  return new;
end $$;

-- Nobody edits or deletes a walk-in sale directly. The only change allowed
-- is the admin's confirmation, made through confirm_walk_in() below.
create or replace function public.walk_in_guard() returns trigger
language plpgsql set search_path = public as $$
begin
  if auth.uid() is null then  -- service role / SQL editor
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  if tg_op = 'DELETE' then
    raise exception 'Walk-in sales cannot be deleted.';
  end if;
  if coalesce(current_setting('app.via_rpc', true), '') <> 'on' then
    raise exception 'Walk-in sales can only be confirmed with the Confirm button.';
  end if;
  return new;
end $$;
drop trigger if exists walk_in_guard on public.walk_in_sales;
create trigger walk_in_guard before update or delete on public.walk_in_sales
  for each row execute function public.walk_in_guard();

-- Admin confirms one sale: records the amount received from the driver.
create or replace function public.confirm_walk_in(
  p_id bigint, p_remitted numeric, p_note text default null)
returns public.walk_in_sales
language plpgsql security definer set search_path = public as $$
declare r public.walk_in_sales;
begin
  if not public.is_admin() then
    raise exception 'Only the admin can confirm walk-in sales.';
  end if;
  if p_remitted is null or p_remitted < 0 then
    raise exception 'Enter the amount received.';
  end if;
  select * into r from public.walk_in_sales where id = p_id for update;
  if not found then raise exception 'Sale not found.'; end if;
  if r.confirmed_at is not null then
    raise exception 'This sale was already confirmed.';
  end if;
  perform set_config('app.via_rpc', 'on', true);
  update public.walk_in_sales
     set remitted_amount = p_remitted,
         confirmed_at    = now(),
         confirmed_by    = auth.uid(),
         confirm_note    = nullif(trim(p_note), '')
   where id = p_id
  returning * into r;
  perform set_config('app.via_rpc', 'off', true);
  return r;
end $$;
grant execute on function public.confirm_walk_in(bigint, numeric, text) to authenticated;

-- Only drivers record walk-in sales now; nobody deletes them.
drop policy if exists "staff record walk-in sales" on public.walk_in_sales;
drop policy if exists "driver records walk-in sales" on public.walk_in_sales;
drop policy if exists "admin deletes walk-in sales" on public.walk_in_sales;
create policy "driver records walk-in sales" on public.walk_in_sales for insert to authenticated
  with check (public.is_driver());

-- Ledger: walk-in "collected" is now what the driver reported.
create or replace view public.transactions_ledger with (security_invoker = true) as
  select 'walk_in'::text as txn_type, id::text as txn_id, sold_at as occurred_at,
         coalesce(customer_name, 'Walk-in customer') as customer_name,
         gallons, amount as expected_amount, collected_amount
    from public.walk_in_sales
  union all
  select 'delivery'::text, order_id::text, collected_at, customer_name,
         gallons, expected_amount, collected_amount
    from public.payments;
