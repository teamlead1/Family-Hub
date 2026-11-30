-- Family Hub — End-to-End Encryption (E2EE) Schema & RLS
-- Run this in the Supabase SQL Editor for project: https://lroziabydnvjfpyfabaw.supabase.co

-- ============================================================================
-- 1. USER IDENTITY & BACKUP KEY COLUMNS (`public.profiles`)
-- ============================================================================
alter table public.profiles
  add column if not exists public_key text,
  add column if not exists encrypted_private_key text,
  add column if not exists key_salt text,
  add column if not exists key_nonce text;

-- ============================================================================
-- 2. WRAPPED GROUP KEYS (`public.circle_keys`)
-- ============================================================================
create table if not exists public.circle_keys (
  id uuid primary key default gen_random_uuid(),
  circle_id uuid not null references public.circles(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  encrypted_circle_key text not null,
  sender_public_key text not null,
  nonce text not null,
  key_version int not null default 1,
  created_at timestamptz not null default now(),
  unique (circle_id, user_id, key_version)
);

create index if not exists idx_circle_keys_circle_user
  on public.circle_keys(circle_id, user_id, key_version desc);

grant select, insert, update on public.circle_keys to authenticated;

alter table public.circle_keys enable row level security;

drop policy if exists "Circle keys: users can view own keys" on public.circle_keys;
create policy "Circle keys: users can view own keys"
  on public.circle_keys for select
  to authenticated
  using (auth.uid() = user_id);

drop policy if exists "Circle keys: circle members can distribute" on public.circle_keys;
create policy "Circle keys: circle members can distribute"
  on public.circle_keys for insert
  to authenticated
  with check (
    public.is_circle_member(circle_id)
    and exists (
      select 1
      from public.circle_members cm
      where cm.circle_id = circle_keys.circle_id
        and cm.user_id = circle_keys.user_id
    )
  );

drop policy if exists "Circle keys: users can update own key" on public.circle_keys;
create policy "Circle keys: users can update own key"
  on public.circle_keys for update
  to authenticated
  using (auth.uid() = user_id)
  with check (
    auth.uid() = user_id
    and public.is_circle_member(circle_id)
  );

alter table public.circle_keys replica identity full;

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'circle_keys'
  ) then
    alter publication supabase_realtime add table public.circle_keys;
  end if;
end $$;

-- ============================================================================
-- 3. MESSAGE ENCRYPTION METADATA (`public.messages`)
-- ============================================================================
alter table public.messages
  add column if not exists is_encrypted boolean not null default false,
  add column if not exists encryption_nonce text,
  add column if not exists key_version int not null default 1;

-- ============================================================================
-- 4. SAFE GROUP KEY COORDINATION HELPERS
-- ============================================================================
create or replace function public.circle_has_any_key(
  p_circle_id uuid,
  p_key_version int default 1
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null or not public.is_circle_member(p_circle_id) then
    raise exception 'Not authorized';
  end if;

  return exists (
    select 1
    from public.circle_keys ck
    where ck.circle_id = p_circle_id
      and ck.key_version = p_key_version
  );
end;
$$;

grant execute on function public.circle_has_any_key(uuid, int) to authenticated;

create or replace function public.get_members_needing_circle_key(
  p_circle_id uuid,
  p_key_version int default 1
)
returns table (
  user_id uuid,
  public_key text
)
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null or not public.is_circle_member(p_circle_id) then
    raise exception 'Not authorized';
  end if;

  return query
  select p.id as user_id, p.public_key
  from public.circle_members cm
  join public.profiles p on p.id = cm.user_id
  left join public.circle_keys ck
    on ck.circle_id = cm.circle_id
   and ck.user_id = cm.user_id
   and ck.key_version = p_key_version
  where cm.circle_id = p_circle_id
    and p.public_key is not null
    and length(trim(p.public_key)) > 0
    and ck.id is null;
end;
$$;

grant execute on function public.get_members_needing_circle_key(uuid, int) to authenticated;
