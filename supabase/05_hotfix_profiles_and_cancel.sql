-- =====================================================================
-- WackySmart HOTFIX (2026-12-07). Run this NOW in the Supabase SQL Editor.
-- Small on purpose so nothing in it can fail. Safe to run again.
--
-- Fixes
--   1. Driver phone edit / delete and admin driver edit:
--        "record "new" has no field "updated_at""
--      and very likely "Add driver" (the create-driver function writes the
--      same profiles table). A trigger in your database stamps updated_at on
--      profiles, but the column did not exist. This adds it.
--   2. Customer "Cancel Order":
--        "violates check constraint delivery_requests_status_check"
--      Your original status rule did not allow 'cancelled'.
-- =====================================================================

-- 1. Columns that "updated_at" triggers expect.
alter table public.profiles add column if not exists updated_at timestamptz default now();
alter table public.delivery_requests add column if not exists updated_at timestamptz default now();

-- 2. Keep only the status rule that allows all 5 statuses.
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

-- 3. Check: this should list only delivery_requests_status_chk.
select conname, pg_get_constraintdef(oid) as rule
  from pg_constraint
 where conrelid = 'public.delivery_requests'::regclass and contype = 'c';
