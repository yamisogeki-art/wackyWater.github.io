-- 07: Fix "violates check constraint customer_transactions_batch_status_check" on Complete Delivery:
--     batch_status is no longer set (the live table does not allow 'ready_to_submit'; the app only
--     checks for 'submitted'). Replaces the 06 version of complete_delivery.
-- (06 note) Fix "cannot insert a non-DEFAULT value into column total_amount" when a driver
--     completes a delivery. In the live database customer_transactions.total_amount is a
--     generated column, so the sale row is now inserted with only the columns that can be
--     written (generated columns are skipped and computed by the database).
-- Safe to run twice (create or replace).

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
  v_row    jsonb;
  v_cols   text;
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

  v_row := jsonb_build_object(
    'customer_id', o.customer_id, 'delivery_request_id', o.id, 'transaction_date', v_today,
    'gallons', v_gal,
    'price_per_gallon', case when v_gal > 0 then (v_total - v_fee) / v_gal else 0 end,
    'delivery_fee_per_gallon', case when v_gal > 0 then v_fee / v_gal else 0 end,
    'total_amount', v_total, 'amount', v_total,
    'amount_paid', case when p_cash_collected then v_total else 0 end,
    'status', case when p_cash_collected then 'paid' else 'unpaid' end,
    'water_type', coalesce(o.water_type, 'purified'),
    'order_type', coalesce(p_order_type, o.order_type, 'refill'),
    'driver_id', v_driver, 'driver_name', v_dname, 'customer_name', o.customer_name,
    'area', o.area, 'location', o.area, 'source_type', 'assigned_delivery',
    'payment_method', 'cod', 'proof_photo_path', p_proof_path);  -- batch_status left out: the table default is used

  -- only real, writable columns (skips generated ones such as total_amount)
  select string_agg(quote_ident(a.attname), ', ') into v_cols
    from pg_attribute a
   where a.attrelid = 'public.customer_transactions'::regclass
     and a.attnum > 0 and not a.attisdropped and a.attgenerated = ''
     and v_row ? a.attname;

  execute format(
    'insert into public.customer_transactions(%1$s)
     select %1$s from jsonb_populate_record(null::public.customer_transactions, $1)
     on conflict (delivery_request_id) where delivery_request_id is not null do nothing',
    v_cols) using v_row;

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

notify pgrst, 'reload schema';

