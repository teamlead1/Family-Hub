-- Family Hub — Unified Auth (Phone + Email on Sign Up, Phone or Email on Sign In)
-- Run this in the Supabase SQL Editor for project: https://lroziabydnvjfpyfabaw.supabase.co

-- 1. Add `phone` and `email` columns to `public.profiles`
alter table public.profiles
  add column if not exists phone text,
  add column if not exists email text;

-- 2. Ensure phone numbers are unique across registered profiles
create unique index if not exists idx_profiles_phone_unique
  on public.profiles(phone)
  where phone is not null;

-- 3. Update signup trigger to store display_name, phone, and email
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, display_name, phone, email)
  values (
    new.id,
    coalesce(
      nullif(trim(new.raw_user_meta_data ->> 'display_name'), ''),
      split_part(coalesce(new.email, 'Member'), '@', 1)
    ),
    nullif(trim(new.raw_user_meta_data ->> 'phone'), ''),
    new.email
  )
  on conflict (id) do update
  set
    display_name = coalesce(nullif(excluded.display_name, ''), public.profiles.display_name),
    phone = coalesce(excluded.phone, public.profiles.phone),
    email = coalesce(excluded.email, public.profiles.email);
  return new;
end;
$$;

-- 4. Security-definer RPC so unauthenticated login can resolve phone -> email
create or replace function public.get_email_by_phone(p_phone text)
returns text
language sql
security definer
stable
set search_path = public
as $$
  select email
  from public.profiles
  where phone = trim(p_phone)
  limit 1;
$$;

grant execute on function public.get_email_by_phone(text) to anon, authenticated;
