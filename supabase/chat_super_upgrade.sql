-- Family Hub — Chat Super-Upgrade (Reactions + Rich Attachments)
-- Run this in the Supabase SQL Editor for project: https://lroziabydnvjfpyfabaw.supabase.co

-- ============================================================================
-- 1. EMOJI REACTIONS (`public.message_reactions`)
-- ============================================================================
create table if not exists public.message_reactions (
  id uuid primary key default gen_random_uuid(),
  message_id uuid not null references public.messages(id) on delete cascade,
  circle_id uuid not null references public.circles(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  emoji text not null,
  created_at timestamptz not null default now(),
  unique (message_id, user_id)
);

create index if not exists idx_message_reactions_circle_message
  on public.message_reactions(circle_id, message_id);

grant select, insert, update, delete on public.message_reactions to authenticated;

alter table public.message_reactions enable row level security;

drop policy if exists "Reactions: circle members can view" on public.message_reactions;
create policy "Reactions: circle members can view"
  on public.message_reactions for select
  to authenticated
  using (public.is_circle_member(circle_id));

drop policy if exists "Reactions: circle members can insert own" on public.message_reactions;
create policy "Reactions: circle members can insert own"
  on public.message_reactions for insert
  to authenticated
  with check (
    public.is_circle_member(circle_id)
    and user_id = auth.uid()
  );

drop policy if exists "Reactions: circle members can update own" on public.message_reactions;
create policy "Reactions: circle members can update own"
  on public.message_reactions for update
  to authenticated
  using (
    public.is_circle_member(circle_id)
    and user_id = auth.uid()
  )
  with check (
    public.is_circle_member(circle_id)
    and user_id = auth.uid()
  );

drop policy if exists "Reactions: circle members can delete own" on public.message_reactions;
create policy "Reactions: circle members can delete own"
  on public.message_reactions for delete
  to authenticated
  using (
    public.is_circle_member(circle_id)
    and user_id = auth.uid()
  );

alter table public.message_reactions replica identity full;

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'message_reactions'
  ) then
    alter publication supabase_realtime add table public.message_reactions;
  end if;
end $$;

-- ============================================================================
-- 2. RICH ATTACHMENTS (`public.messages` & `chat-media` bucket)
-- ============================================================================
alter table public.messages
  add column if not exists attachment_type text not null default 'text',
  add column if not exists attachment_meta jsonb;

update storage.buckets
set
  file_size_limit = 26214400,
  allowed_mime_types = null
where id = 'chat-media';
