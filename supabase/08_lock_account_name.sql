-- WackySmart 08: account name is fixed after registration.
-- update_my_profile now ignores p_full_name, so a user cannot rename the
-- account from the app or by calling the function directly. Phone stays editable.
-- Admins can still correct a name in the Supabase table editor if needed.
-- Safe to run twice (create or replace, same signature as 01).

create or replace function public.update_my_profile(p_full_name text default null, p_phone text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then
    raise exception 'Please sign in first.';
  end if;
  if p_phone is not null and p_phone <> '' and p_phone !~ '^(09[0-9]{9}|\+639[0-9]{9})$' then
    raise exception 'Enter a mobile number like 09171234567.';
  end if;
  -- p_full_name is kept in the signature for old app builds but no longer used.
  update public.profiles
     set phone = case when p_phone is null then phone else nullif(trim(p_phone), '') end
   where id = auth.uid();
end $$;

grant execute on function public.update_my_profile(text, text) to authenticated;
