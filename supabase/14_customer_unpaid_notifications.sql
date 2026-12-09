-- =====================================================================
-- WackySmart 14: "Unpaid" notification for customers.
-- Run once in the Supabase SQL Editor. Safe to run again.
--
-- When an order is marked Delivered but its sale is saved as unpaid
-- (the driver did not collect the full amount), the customer gets a row in
-- customer_notifications. The app shows it at once (Realtime): a phone
-- notification and a red "Unpaid" banner. When the payment is recorded
-- later (record_payment inserts into payments), the notification is marked
-- read, so the banner disappears.
-- The app builds the words itself (tr(), English/Tagalog/Bisaya) from
-- kind, gallons and amount, so nothing here is language-specific.
-- =====================================================================

create table if not exists public.customer_notifications (
  id          bigint generated always as identity primary key,
  customer_id uuid not null references public.profiles(id),
  kind        text not null,              -- 'order_unpaid'
  order_id    text,                       -- delivery_requests.id as text
  gallons     numeric,
  amount      numeric,                    -- amount still due (₱)
  created_at  timestamptz not null default now(),
  read_at     timestamptz
);
create index if not exists customer_notifications_customer_idx
  on public.customer_notifications (customer_id, created_at desc);
-- one "unpaid" notification per order, even if the triggers fire twice
create unique index if not exists customer_notifications_one_per_order
  on public.customer_notifications (kind, order_id) where order_id is not null;

alter table public.customer_notifications enable row level security;
drop policy if exists "customer reads own notifications" on public.customer_notifications;
drop policy if exists "customer marks own notifications read" on public.customer_notifications;
drop policy if exists "admin reads customer notifications" on public.customer_notifications;
create policy "customer reads own notifications" on public.customer_notifications
  for select to authenticated using (customer_id = auth.uid());
create policy "customer marks own notifications read" on public.customer_notifications
  for update to authenticated using (customer_id = auth.uid()) with check (customer_id = auth.uid());
create policy "admin reads customer notifications" on public.customer_notifications
  for select to authenticated using (public.is_admin());
revoke all on public.customer_notifications from anon;
-- customers may only read and set read_at; rows are written by the triggers below
revoke insert, update, delete on public.customer_notifications from authenticated;
grant select, update (read_at) on public.customer_notifications to authenticated;

do $$
begin
  if not exists (select 1 from pg_publication_tables
                  where pubname = 'supabase_realtime' and schemaname = 'public'
                    and tablename = 'customer_notifications') then
    alter publication supabase_realtime add table public.customer_notifications;
  end if;
exception when undefined_object then
  raise notice 'supabase_realtime publication not found; customers will see the notice on refresh.';
end $$;

-- ---------------------------------------------------------------------
-- Writes the notice if the order is delivered and its sale is unpaid.
-- Reads the sale row as json so it works whichever amount columns the
-- live table has (total_amount may be a generated column, amount may be absent).
-- ---------------------------------------------------------------------
create or replace function public.notify_customer_if_unpaid(p_order_id text)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_order  public.delivery_requests;
  v_tx     jsonb;
  v_total  numeric;
  v_paid   numeric;
begin
  select * into v_order from public.delivery_requests where id::text = p_order_id;
  if not found or v_order.status <> 'delivered' or v_order.customer_id is null then
    return;
  end if;
  -- already paid through the payments table (cash collected at delivery or later)
  if exists (select 1 from public.payments where order_id::text = p_order_id) then
    return;
  end if;
  select to_jsonb(t) into v_tx
    from public.customer_transactions t
   where t.delivery_request_id::text = p_order_id
   limit 1;
  if v_tx is null then
    return;  -- no sale row yet; the insert trigger below will call again
  end if;
  v_total := coalesce(nullif(v_tx->>'total_amount', '')::numeric, nullif(v_tx->>'amount', '')::numeric, 0);
  v_paid  := coalesce(nullif(v_tx->>'amount_paid', '')::numeric, 0);
  if v_total <= 0 or v_paid + 0.005 >= v_total then
    return;  -- nothing due
  end if;

  insert into public.customer_notifications(customer_id, kind, order_id, gallons, amount)
  values (v_order.customer_id, 'order_unpaid', p_order_id,
          coalesce(v_order.gallons_requested, nullif(v_tx->>'gallons', '')::numeric),
          v_total - v_paid)
  on conflict (kind, order_id) where order_id is not null do nothing;
end $$;
revoke all on function public.notify_customer_if_unpaid(text) from public, anon, authenticated;

-- 1) the sale row is written right after complete_delivery marks the order delivered
create or replace function public.trg_customer_tx_unpaid() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.delivery_request_id is not null then
    perform public.notify_customer_if_unpaid(new.delivery_request_id::text);
  end if;
  return null;
end $$;
drop trigger if exists notify_customer_unpaid_tx on public.customer_transactions;
create trigger notify_customer_unpaid_tx after insert on public.customer_transactions
  for each row execute function public.trg_customer_tx_unpaid();

-- 2) an order marked delivered by any other path whose sale row already exists
create or replace function public.trg_order_delivered_unpaid() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'delivered' and old.status is distinct from 'delivered' then
    perform public.notify_customer_if_unpaid(new.id::text);
  end if;
  return null;
end $$;
drop trigger if exists notify_customer_unpaid_order on public.delivery_requests;
create trigger notify_customer_unpaid_order after update of status on public.delivery_requests
  for each row execute function public.trg_order_delivered_unpaid();

-- 3) payment recorded later -> the unpaid notice is done (banner disappears)
create or replace function public.trg_payment_clears_unpaid() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update public.customer_notifications
     set read_at = coalesce(read_at, now())
   where kind = 'order_unpaid' and order_id = new.order_id::text;
  return null;
end $$;
drop trigger if exists payment_clears_unpaid on public.payments;
create trigger payment_clears_unpaid after insert on public.payments
  for each row execute function public.trg_payment_clears_unpaid();

notify pgrst, 'reload schema';
