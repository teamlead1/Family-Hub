-- Family Hub — 1-on-1 WebRTC Audio & Video Call Signaling
-- Run this in the Supabase SQL Editor for project: https://lroziabydnvjfpyfabaw.supabase.co

-- ============================================================================
-- 1. TABLES
-- ============================================================================
create table if not exists public.call_sessions (
  id uuid primary key default gen_random_uuid(),
  circle_id uuid not null references public.circles(id) on delete cascade,
  caller_id uuid not null references public.profiles(id) on delete cascade,
  callee_id uuid not null references public.profiles(id) on delete cascade,
  call_type text not null check (call_type in ('audio', 'video')),
  status text not null default 'ringing' check (
    status in ('ringing', 'connected', 'ended', 'declined', 'missed')
  ),
  offer jsonb,
  answer jsonb,
  created_at timestamptz not null default now(),
  ended_at timestamptz
);

create table if not exists public.call_ice_candidates (
  id uuid primary key default gen_random_uuid(),
  call_id uuid not null references public.call_sessions(id) on delete cascade,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  candidate jsonb not null,
  created_at timestamptz not null default now()
);

-- ============================================================================
-- 2. INDEXES & GRANTS
-- ============================================================================
create index if not exists idx_call_sessions_callee_status
  on public.call_sessions(callee_id, status);

create index if not exists idx_call_ice_candidates_call_id
  on public.call_ice_candidates(call_id);

grant select, insert, update on public.call_sessions to authenticated;
grant select, insert on public.call_ice_candidates to authenticated;

-- ============================================================================
-- 3. ROW LEVEL SECURITY (RLS)
-- ============================================================================
alter table public.call_sessions enable row level security;
alter table public.call_ice_candidates enable row level security;

drop policy if exists "Call sessions: participants can view" on public.call_sessions;
create policy "Call sessions: participants can view"
  on public.call_sessions for select
  to authenticated
  using (
    (auth.uid() = caller_id or auth.uid() = callee_id)
    and public.is_circle_member(circle_id)
  );

drop policy if exists "Call sessions: participants can insert" on public.call_sessions;
create policy "Call sessions: participants can insert"
  on public.call_sessions for insert
  to authenticated
  with check (
    (auth.uid() = caller_id or auth.uid() = callee_id)
    and public.is_circle_member(circle_id)
  );

drop policy if exists "Call sessions: participants can update" on public.call_sessions;
create policy "Call sessions: participants can update"
  on public.call_sessions for update
  to authenticated
  using (
    (auth.uid() = caller_id or auth.uid() = callee_id)
    and public.is_circle_member(circle_id)
  )
  with check (
    (auth.uid() = caller_id or auth.uid() = callee_id)
    and public.is_circle_member(circle_id)
  );

drop policy if exists "ICE candidates: participants can view" on public.call_ice_candidates;
create policy "ICE candidates: participants can view"
  on public.call_ice_candidates for select
  to authenticated
  using (
    exists (
      select 1
      from public.call_sessions cs
      where cs.id = call_id
        and (cs.caller_id = auth.uid() or cs.callee_id = auth.uid())
    )
  );

drop policy if exists "ICE candidates: participants can insert" on public.call_ice_candidates;
create policy "ICE candidates: participants can insert"
  on public.call_ice_candidates for insert
  to authenticated
  with check (
    sender_id = auth.uid()
    and exists (
      select 1
      from public.call_sessions cs
      where cs.id = call_id
        and (cs.caller_id = auth.uid() or cs.callee_id = auth.uid())
    )
  );

-- ============================================================================
-- 4. SUPABASE REALTIME
-- ============================================================================
alter table public.call_sessions replica identity full;
alter table public.call_ice_candidates replica identity full;

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'call_sessions'
  ) then
    alter publication supabase_realtime add table public.call_sessions;
  end if;

  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'call_ice_candidates'
  ) then
    alter publication supabase_realtime add table public.call_ice_candidates;
  end if;
end $$;
