-- WackySmart 09 HOTFIX: Complete Delivery fails with
--   new row for relation "customer_transactions" violates check constraint
--   "customer_transactions_source_type_check"
-- complete_delivery saves the sale with source_type = 'assigned_delivery', but the
-- live table's rule does not allow that value. This file rebuilds the rule so it
-- allows 'assigned_delivery', 'delivery', 'walk_in', plus every value already
-- stored in the table (so no existing row breaks). Safe to run twice.

do $$
declare
  v_allowed text;
begin
  select string_agg(quote_literal(v), ', ' order by v) into v_allowed
    from (
      select distinct source_type::text as v from public.customer_transactions where source_type is not null
      union select 'assigned_delivery'
      union select 'delivery'
      union select 'walk_in'
    ) s;

  alter table public.customer_transactions
    drop constraint if exists customer_transactions_source_type_check;

  execute format(
    'alter table public.customer_transactions add constraint customer_transactions_source_type_check
       check (source_type is null or source_type in (%s))', v_allowed);
end $$;

-- Check: the result should list 'assigned_delivery' among the allowed values.
select pg_get_constraintdef(oid) as source_type_rule
  from pg_constraint
 where conname = 'customer_transactions_source_type_check';
