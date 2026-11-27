-- Family Hub (Close-Circle) Database Schema
-- Run this in the Supabase SQL Editor for project: https://lroziabydnvjfpyfabaw.supabase.co

-- ============================================================================
-- 1. EXTENSIONS
-- ============================================================================
create extension if not exists pgcrypto;

-- ============================================================================
-- 2. TABLES
-- ============================================================================

-- User profiles (1-to-1 with auth.users)
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default '',
  avatar_url text,
  fcm_token text,
  created_at timestamptz not null default now()
);

-- Family Circles (2-15 members connected by a 6-char invite code)
create table if not exists public.circles (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  invite_code text not null unique check (
    char_length(invite_code) = 6 and invite_code = upper(invite_code)
  ),
  created_by uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);

-- Circle memberships
create table if not exists public.circle_members (
  circle_id uuid not null references public.circles(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  role text not null default 'member' check (role in ('admin', 'member')),
  joined_at timestamptz not null default now(),
  primary key (circle_id, user_id)
);

-- Chat messages (receiver_id IS NULL => Family Room group chat; non-null => 1-on-1 DM)
create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  circle_id uuid not null references public.circles(id) on delete cascade,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  receiver_id uuid references public.profiles(id) on delete cascade,
  content text not null default '',
  image_url text,
  is_read boolean not null default false,
  created_at timestamptz not null default now()
);

-- Shared real-time checklists (Groceries, To-Dos, etc.)
create table if not exists public.list_items (
  id uuid primary key default gen_random_uuid(),
  circle_id uuid not null references public.circles(id) on delete cascade,
  list_name text not null default 'Groceries',
  label text not null,
  is_checked boolean not null default false,
  updated_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now()
);

-- Pinned info cards on the Board tab
create table if not exists public.pinned_notes (
  id uuid primary key default gen_random_uuid(),
  circle_id uuid not null references public.circles(id) on delete cascade,
  title text not null,
  body text not null,
  category text not null default 'General',
  updated_at timestamptz not null default now()
);

-- ============================================================================
-- 3. INDEXES
-- ============================================================================
create index if not exists idx_circle_members_user_id
  on public.circle_members(user_id);

create index if not exists idx_messages_circle_created
  on public.messages(circle_id, created_at desc);

create index if not exists idx_list_items_circle_list
  on public.list_items(circle_id, list_name, created_at);

create index if not exists idx_pinned_notes_circle_updated
  on public.pinned_notes(circle_id, updated_at desc);

-- ============================================================================
-- 4. HELPER FUNCTIONS & TRIGGERS
-- ============================================================================

-- Auto-create a profile row when a new user signs up via Supabase Auth
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, display_name)
  values (
    new.id,
    coalesce(
      nullif(trim(new.raw_user_meta_data ->> 'display_name'), ''),
      split_part(coalesce(new.email, 'Member'), '@', 1)
    )
  )
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Security-definer membership check to prevent RLS recursion on circle_members
create or replace function public.is_circle_member(p_circle_id uuid)
returns boolean
language sql
security definer
stable
set search_path = public
as $$
  select exists (
    select 1
    from public.circle_members
    where circle_id = p_circle_id
      and user_id = auth.uid()
  );
$$;

create or replace function public.is_circle_admin(p_circle_id uuid)
returns boolean
language sql
security definer
stable
set search_path = public
as $$
  select exists (
    select 1
    from public.circle_members
    where circle_id = p_circle_id
      and user_id = auth.uid()
      and role = 'admin'
  );
$$;

-- Join a circle using its 6-character invite code (bypasses circles SELECT RLS safely)
create or replace function public.join_circle_by_code(p_invite_code text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_circle_id uuid;
  v_member_count int;
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  select id into v_circle_id
  from public.circles
  where invite_code = upper(trim(p_invite_code));

  if v_circle_id is null then
    raise exception 'Invalid invite code';
  end if;

  -- Idempotent if already a member
  if exists (
    select 1 from public.circle_members
    where circle_id = v_circle_id and user_id = v_uid
  ) then
    return v_circle_id;
  end if;

  select count(*) into v_member_count
  from public.circle_members
  where circle_id = v_circle_id;

  if v_member_count >= 15 then
    raise exception 'This circle has reached the maximum of 15 members';
  end if;

  insert into public.circle_members (circle_id, user_id, role)
  values (v_circle_id, v_uid, 'member');

  return v_circle_id;
end;
$$;

-- ============================================================================
-- 5. GRANTS & ROW LEVEL SECURITY (RLS)
-- ============================================================================
grant usage on schema public to authenticated;
grant select, insert, update, delete on all tables in schema public to authenticated;
grant execute on function public.is_circle_member(uuid) to authenticated;
grant execute on function public.is_circle_admin(uuid) to authenticated;
grant execute on function public.join_circle_by_code(text) to authenticated;

alter table public.profiles enable row level security;
alter table public.circles enable row level security;
alter table public.circle_members enable row level security;
alter table public.messages enable row level security;
alter table public.list_items enable row level security;
alter table public.pinned_notes enable row level security;

-- PROFILES
create policy "Profiles: view self or circle members"
  on public.profiles for select
  to authenticated
  using (
    id = auth.uid()
    or exists (
      select 1
      from public.circle_members cm1
      join public.circle_members cm2 on cm1.circle_id = cm2.circle_id
      where cm1.user_id = auth.uid()
        and cm2.user_id = profiles.id
    )
  );

create policy "Profiles: insert own"
  on public.profiles for insert
  to authenticated
  with check (id = auth.uid());

create policy "Profiles: update own"
  on public.profiles for update
  to authenticated
  using (id = auth.uid())
  with check (id = auth.uid());

-- CIRCLES
create policy "Circles: view if member or creator"
  on public.circles for select
  to authenticated
  using (public.is_circle_member(id) or created_by = auth.uid());

create policy "Circles: create own"
  on public.circles for insert
  to authenticated
  with check (created_by = auth.uid());

create policy "Circles: update by admin"
  on public.circles for update
  to authenticated
  using (public.is_circle_admin(id) or created_by = auth.uid())
  with check (public.is_circle_admin(id) or created_by = auth.uid());

create policy "Circles: delete by creator"
  on public.circles for delete
  to authenticated
  using (created_by = auth.uid());

-- CIRCLE MEMBERS
create policy "Circle members: view same circle"
  on public.circle_members for select
  to authenticated
  using (public.is_circle_member(circle_id));

create policy "Circle members: insert self"
  on public.circle_members for insert
  to authenticated
  with check (user_id = auth.uid());

create policy "Circle members: leave or admin remove"
  on public.circle_members for delete
  to authenticated
  using (user_id = auth.uid() or public.is_circle_admin(circle_id));

-- MESSAGES
create policy "Messages: view circle room or own DMs"
  on public.messages for select
  to authenticated
  using (
    public.is_circle_member(circle_id)
    and (
      receiver_id is null
      or sender_id = auth.uid()
      or receiver_id = auth.uid()
    )
  );

create policy "Messages: send in own circle"
  on public.messages for insert
  to authenticated
  with check (
    public.is_circle_member(circle_id)
    and sender_id = auth.uid()
  );

create policy "Messages: update read status in own circle"
  on public.messages for update
  to authenticated
  using (
    public.is_circle_member(circle_id)
    and (
      receiver_id is null
      or receiver_id = auth.uid()
      or sender_id = auth.uid()
    )
  )
  with check (public.is_circle_member(circle_id));

create policy "Messages: delete own"
  on public.messages for delete
  to authenticated
  using (sender_id = auth.uid());

-- LIST ITEMS
create policy "List items: view in own circle"
  on public.list_items for select
  to authenticated
  using (public.is_circle_member(circle_id));

create policy "List items: insert in own circle"
  on public.list_items for insert
  to authenticated
  with check (public.is_circle_member(circle_id));

create policy "List items: update in own circle"
  on public.list_items for update
  to authenticated
  using (public.is_circle_member(circle_id))
  with check (public.is_circle_member(circle_id));

create policy "List items: delete in own circle"
  on public.list_items for delete
  to authenticated
  using (public.is_circle_member(circle_id));

-- PINNED NOTES
create policy "Pinned notes: view in own circle"
  on public.pinned_notes for select
  to authenticated
  using (public.is_circle_member(circle_id));

create policy "Pinned notes: insert in own circle"
  on public.pinned_notes for insert
  to authenticated
  with check (public.is_circle_member(circle_id));

create policy "Pinned notes: update in own circle"
  on public.pinned_notes for update
  to authenticated
  using (public.is_circle_member(circle_id))
  with check (public.is_circle_member(circle_id));

create policy "Pinned notes: delete in own circle"
  on public.pinned_notes for delete
  to authenticated
  using (public.is_circle_member(circle_id));

-- ============================================================================
-- 6. SUPABASE REALTIME
-- ============================================================================
alter table public.messages replica identity full;
alter table public.list_items replica identity full;

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'messages'
  ) then
    alter publication supabase_realtime add table public.messages;
  end if;

  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'list_items'
  ) then
    alter publication supabase_realtime add table public.list_items;
  end if;
end $$;
