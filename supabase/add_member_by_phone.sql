-- Family Hub — Add Members from Phone Contacts RPCs
-- Run this in the Supabase SQL Editor for project: https://lroziabydnvjfpyfabaw.supabase.co

-- 1. Batch-match normalized phone numbers (+91XXXXXXXXXX) against registered profiles
create or replace function public.find_registered_phones(p_phones text[])
returns table (
  id uuid,
  display_name text,
  phone text,
  avatar_url text
)
language sql
security definer
stable
set search_path = public
as $$
  select
    p.id,
    p.display_name,
    p.phone,
    p.avatar_url
  from public.profiles p
  where p.phone = any(p_phones);
$$;

grant execute on function public.find_registered_phones(text[]) to authenticated;

-- 2. Add a registered user to a circle by normalized phone number
create or replace function public.add_circle_member_by_phone(
  p_circle_id uuid,
  p_phone text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_target_user_id uuid;
  v_member_count int;
begin
  if not public.is_circle_member(p_circle_id) then
    raise exception 'Only circle members can add new members';
  end if;

  select id into v_target_user_id
  from public.profiles
  where phone = trim(p_phone)
  limit 1;

  if v_target_user_id is null then
    raise exception 'User not found';
  end if;

  if exists (
    select 1 from public.circle_members
    where circle_id = p_circle_id and user_id = v_target_user_id
  ) then
    return;
  end if;

  select count(*) into v_member_count
  from public.circle_members
  where circle_id = p_circle_id;

  if v_member_count >= 15 then
    raise exception 'This circle has reached the maximum of 15 members';
  end if;

  insert into public.circle_members (circle_id, user_id, role)
  values (p_circle_id, v_target_user_id, 'member')
  on conflict do nothing;
end;
$$;

grant execute on function public.add_circle_member_by_phone(uuid, text) to authenticated;
