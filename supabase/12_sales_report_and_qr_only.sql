-- =====================================================================
-- WackySmart 12: one sales report, QR-only cash receiving, direct-order
-- customers in Damaged Gallons, sales split by source for the forecast.
-- Run once in the Supabase SQL Editor, AFTER 02, 10 and 11. Safe to run again.
--
--  1. Damaged gallons can be charged to a direct-order customer (no app
--     account): customer_id may be empty when customer_name is given.
--     New column customer_type = 'app' | 'direct'.
--  2. Cash is received ONLY by scanning the driver's QR:
--       - the admin can no longer insert remittances by hand (the old
--         "Receive" button); confirm_remittance() still writes them;
--       - confirm_walk_in() (the old per-sale "Confirm" button) is no
--         longer callable from the app.
--  3. daily_sales gets a new last column `source`:
--       app_order | direct_order | walk_in | gallon_log
--     (`channel` is unchanged, so older screens and scripts keep working).
--     New view daily_sales_by_source: gallons per day per source.
--  4. New view sales_report: every sale in ONE list (app orders, direct
--     orders, walk-ins, and delivery payments that have no sale row), with
--     expected and collected money. Everything that was in the Transactions
--     Ledger is in here; the admin's Sales / Reports screen reads it.
--  5. Fix: "Payment received" on an already-paid order no longer fails
--     (HTTP 409); record_payment returns the existing payment instead.
-- =====================================================================

do $$
begin
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'walk_in_sales'
                    and column_name = 'sale_type') then
    raise exception 'Run supabase/11_driver_remittance_module.sql first, then run this file again.';
  end if;
end $$;

-- ---------------------------------------------------------------------
-- 1. Damaged gallons: app or direct-order customer
-- ---------------------------------------------------------------------
alter table public.damaged_gallons alter column customer_id drop not null;
alter table public.damaged_gallons add column if not exists customer_type text not null default 'app';
alter table public.damaged_gallons drop constraint if exists damaged_gallons_customer_type_chk;
alter table public.damaged_gallons add constraint damaged_gallons_customer_type_chk
  check (customer_type in ('app', 'direct'));
alter table public.damaged_gallons drop constraint if exists damaged_gallons_has_customer_chk;
alter table public.damaged_gallons add constraint damaged_gallons_has_customer_chk
  check (customer_id is not null or nullif(trim(customer_name), '') is not null);

-- ---------------------------------------------------------------------
-- 2. Cash received only through the QR scan
-- ---------------------------------------------------------------------
drop policy if exists "only admin records a remittance" on public.remittances;
-- (no insert policy = nobody inserts from the app; confirm_remittance is
--  security definer and still records the QR remittances)
revoke execute on function public.confirm_walk_in(bigint, numeric, text) from authenticated;

-- ---------------------------------------------------------------------
-- 3. daily_sales + source (same columns as in 11, plus `source` at the end)
-- ---------------------------------------------------------------------
create or replace view public.daily_sales with (security_invoker = true) as
  select ct.transaction_date::date as sale_date,
         coalesce(ct.area, ct.location) as area,
         ct.gallons::numeric as gallons,
         case when ct.source_type = 'walk_in' then 'walk_in' else 'delivery' end as channel,
         case when ct.source_type = 'walk_in' then 'walk_in' else 'app_order' end as source
    from public.customer_transactions ct
   where ct.gallons is not null
  union all
  select (w.sold_at at time zone 'Asia/Manila')::date, w.area, w.gallons,
         case when w.sale_type = 'direct_delivery' then 'delivery' else 'walk_in' end,
         case when w.sale_type = 'direct_delivery' then 'direct_order' else 'walk_in' end
    from public.walk_in_sales w
  union all
  select g.log_date::date, g.area, g.gallons::numeric, 'manual_log', 'gallon_log'
    from public.gallon_logs g
   where g.gallons is not null;

create or replace view public.daily_sales_by_source with (security_invoker = true) as
  select sale_date, source, sum(gallons) as gallons
    from public.daily_sales
   group by sale_date, source;

grant select on public.daily_sales_by_source to authenticated;

-- ---------------------------------------------------------------------
-- 4. One sales report (all sales + the old ledger)
-- ---------------------------------------------------------------------
create or replace view public.sales_report with (security_invoker = true) as
  -- App orders (delivered through the app) and old walk-ins saved as transactions
  select case when ct.source_type = 'walk_in' then 'walk_in' else 'app_order' end::text as source,
         'customer_transactions'::text as record_table,
         ct.id::text as record_id,
         coalesce(ct.created_at, ct.transaction_date::timestamptz) as occurred_at,
         ct.transaction_date::date as sale_date,
         ct.customer_id::text as customer_id,
         ct.customer_name,
         coalesce(ct.area, ct.location) as area,
         ct.driver_id::text as driver_id,
         ct.gallons::numeric as gallons,
         coalesce(ct.total_amount,
                  ct.gallons * (coalesce(ct.price_per_gallon, 0) + coalesce(ct.delivery_fee_per_gallon, 0)))::numeric
           as expected_amount,
         coalesce(p.collected_amount, ct.amount_paid, 0)::numeric as collected_amount,
         case when p.order_id is not null or coalesce(ct.amount_paid, 0) > 0 then 'paid' else 'unpaid' end::text
           as money_status,
         ct.order_type::text as order_type
    from public.customer_transactions ct
    left join public.payments p on p.order_id = ct.delivery_request_id
   where ct.gallons is not null
  union all
  -- Direct orders and walk-ins recorded by drivers
  select case when w.sale_type = 'direct_delivery' then 'direct_order' else 'walk_in' end,
         'walk_in_sales', w.id::text, w.sold_at,
         (w.sold_at at time zone 'Asia/Manila')::date,
         null,
         coalesce(w.customer_name, case when w.sale_type = 'direct_delivery'
                                        then 'Direct order' else 'Walk-in customer' end),
         w.area, w.created_by::text, w.gallons, w.amount,
         coalesce(w.collected_amount, w.amount),
         case when w.confirmed_at is null then 'not_remitted' else 'remitted' end,
         null
    from public.walk_in_sales w
  union all
  -- Delivery payments whose sale row is missing (older data): still listed
  select 'app_order', 'payments', p.order_id::text, p.collected_at,
         (p.collected_at at time zone 'Asia/Manila')::date,
         p.customer_id::text, p.customer_name, null, p.driver_id::text,
         p.gallons, p.expected_amount, p.collected_amount, 'paid', null
    from public.payments p
   where not exists (select 1 from public.customer_transactions ct
                      where ct.delivery_request_id = p.order_id);

grant select on public.sales_report to authenticated;

-- ---------------------------------------------------------------------
-- 5. Fix: "Payment received" on an order that is already paid.
--    Before: a second payment row was refused by the database (HTTP 409,
--    duplicate order_id) and the driver saw an unclear error. Now the
--    function returns the existing payment with already_paid = true.
-- ---------------------------------------------------------------------
create or replace function public.record_payment(p_order_id text, p_collected numeric default null)
returns json language plpgsql security definer set search_path = public as $$
declare
  o       public.delivery_requests;
  v_dname text;
  v_amt   numeric;
  v_paid  public.payments;
begin
  select * into o from public.delivery_requests where id::text = p_order_id for update;
  if not found then
    raise exception 'Order not found.';
  end if;
  if not (public.is_admin() or o.driver_id = auth.uid()) then
    raise exception 'This order is not assigned to you.';
  end if;
  if o.status <> 'delivered' then
    raise exception 'Only delivered orders can be paid.';
  end if;

  select * into v_paid from public.payments where order_id = o.id;
  if found then                      -- already paid: nothing to add (payments are append-only)
    return json_build_object('order_id', o.id, 'collected', v_paid.collected_amount,
                             'already_paid', true, 'driver_name', v_paid.driver_name,
                             'collected_at', v_paid.collected_at);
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
  return json_build_object('order_id', o.id, 'collected', v_amt, 'already_paid', false);
end $$;

revoke all on function public.record_payment(text, numeric) from public, anon;
grant execute on function public.record_payment(text, numeric) to authenticated;
