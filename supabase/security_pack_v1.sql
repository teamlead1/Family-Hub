-- Family Hub — Security Pack v1 (Private Chat Media + RLS Audit)
-- Run this in the Supabase SQL Editor for project: https://lroziabydnvjfpyfabaw.supabase.co

-- ============================================================================
-- 1. PRIVATE CHAT ATTACHMENTS BUCKET (`chat-media`) & STORAGE RLS
-- ============================================================================
-- Ensure optional media relay/attachment columns exist before referencing them in policies
alter table public.messages
  add column if not exists attachment_type text not null default 'text',
  add column if not exists attachment_meta jsonb,
  add column if not exists media_downloaded_by uuid[] not null default '{}',
  add column if not exists media_purged_at timestamptz;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('chat-media', 'chat-media', false, 52428800, null)
on conflict (id) do update
set
  public = false,
  file_size_limit = coalesce(storage.buckets.file_size_limit, 52428800);

-- Expected object path: {circle_id}/{sender_id}/{filename}
drop policy if exists "Chat media: circle members can view" on storage.objects;
create policy "Chat media: circle members can view"
  on storage.objects for select
  to authenticated
  using (
    bucket_id = 'chat-media'
    and (
      (
        (storage.foldername(name))[1] ~* '^[0-9a-f-]{36}$'
        and public.is_circle_member(((storage.foldername(name))[1])::uuid)
        and not exists (
          select 1
          from public.messages m
          where m.image_url = name
            and m.receiver_id is not null
            and m.sender_id <> auth.uid()
            and m.receiver_id <> auth.uid()
        )
      )
      or (
        (storage.foldername(name))[2] = auth.uid()::text
        and (storage.foldername(name))[1] ~* '^[0-9a-f-]{36}$'
        and public.is_circle_member(((storage.foldername(name))[1])::uuid)
      )
    )
  );

drop policy if exists "Chat media: circle members can upload" on storage.objects;
create policy "Chat media: circle members can upload"
  on storage.objects for insert
  to authenticated
  with check (
    bucket_id = 'chat-media'
    and (storage.foldername(name))[1] ~* '^[0-9a-f-]{36}$'
    and public.is_circle_member(((storage.foldername(name))[1])::uuid)
    and (storage.foldername(name))[2] = auth.uid()::text
  );

drop policy if exists "Chat media: senders can delete own" on storage.objects;
drop policy if exists "Chat media: authorized cleanup or sender delete" on storage.objects;
create policy "Chat media: authorized cleanup or sender delete"
  on storage.objects for delete
  to authenticated
  using (
    bucket_id = 'chat-media'
    and (
      (
        (storage.foldername(name))[2] = auth.uid()::text
        and (storage.foldername(name))[1] ~* '^[0-9a-f-]{36}$'
        and public.is_circle_member(((storage.foldername(name))[1])::uuid)
      )
      or exists (
        select 1
        from public.messages m
        where m.image_url = name
          and m.attachment_type = 'video'
          and public.is_circle_member(m.circle_id)
          and (
            (
              m.receiver_id is not null
              and m.receiver_id = auth.uid()
              and auth.uid() = any(m.media_downloaded_by)
            )
            or (
              m.receiver_id is null
              and coalesce(array_length(m.media_downloaded_by, 1), 0) > 0
              and not exists (
                select 1
                from public.circle_members cm
                where cm.circle_id = m.circle_id
                  and cm.user_id <> m.sender_id
                  and not (cm.user_id = any(m.media_downloaded_by))
              )
            )
          )
      )
    )
  );

-- ============================================================================
-- 2. AUDITED & TIGHTENED RLS: `public.messages`
-- ============================================================================
alter table public.messages enable row level security;

drop policy if exists "Messages: view circle room or own DMs" on public.messages;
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

drop policy if exists "Messages: send in own circle" on public.messages;
create policy "Messages: send in own circle"
  on public.messages for insert
  to authenticated
  with check (
    public.is_circle_member(circle_id)
    and sender_id = auth.uid()
    and (
      receiver_id is null
      or exists (
        select 1
        from public.circle_members cm
        where cm.circle_id = messages.circle_id
          and cm.user_id = messages.receiver_id
      )
    )
  );

drop policy if exists "Messages: update read status in own circle" on public.messages;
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
  with check (
    public.is_circle_member(circle_id)
    and (
      receiver_id is null
      or receiver_id = auth.uid()
      or sender_id = auth.uid()
    )
  );

drop policy if exists "Messages: delete own" on public.messages;
drop policy if exists "Messages: delete own within 5 minutes" on public.messages;
create policy "Messages: delete own within 5 minutes"
  on public.messages for delete
  to authenticated
  using (
    public.is_circle_member(circle_id)
    and sender_id = auth.uid()
    and created_at > (now() - interval '5 minutes')
  );

-- ============================================================================
-- 3. AUDITED RLS: `public.list_items` & `public.pinned_notes`
-- ============================================================================
alter table public.list_items enable row level security;

drop policy if exists "List items: view in own circle" on public.list_items;
create policy "List items: view in own circle"
  on public.list_items for select
  to authenticated
  using (public.is_circle_member(circle_id));

drop policy if exists "List items: insert in own circle" on public.list_items;
create policy "List items: insert in own circle"
  on public.list_items for insert
  to authenticated
  with check (public.is_circle_member(circle_id));

drop policy if exists "List items: update in own circle" on public.list_items;
create policy "List items: update in own circle"
  on public.list_items for update
  to authenticated
  using (public.is_circle_member(circle_id))
  with check (public.is_circle_member(circle_id));

drop policy if exists "List items: delete in own circle" on public.list_items;
create policy "List items: delete in own circle"
  on public.list_items for delete
  to authenticated
  using (public.is_circle_member(circle_id));

alter table public.pinned_notes enable row level security;

drop policy if exists "Pinned notes: view in own circle" on public.pinned_notes;
create policy "Pinned notes: view in own circle"
  on public.pinned_notes for select
  to authenticated
  using (public.is_circle_member(circle_id));

drop policy if exists "Pinned notes: insert in own circle" on public.pinned_notes;
create policy "Pinned notes: insert in own circle"
  on public.pinned_notes for insert
  to authenticated
  with check (public.is_circle_member(circle_id));

drop policy if exists "Pinned notes: update in own circle" on public.pinned_notes;
create policy "Pinned notes: update in own circle"
  on public.pinned_notes for update
  to authenticated
  using (public.is_circle_member(circle_id))
  with check (public.is_circle_member(circle_id));

drop policy if exists "Pinned notes: delete in own circle" on public.pinned_notes;
create policy "Pinned notes: delete in own circle"
  on public.pinned_notes for delete
  to authenticated
  using (public.is_circle_member(circle_id));

-- ============================================================================
-- 4. AUDITED & TIGHTENED RLS: `public.message_reactions`
-- ============================================================================
alter table public.message_reactions enable row level security;

drop policy if exists "Reactions: circle members can view" on public.message_reactions;
create policy "Reactions: circle members can view"
  on public.message_reactions for select
  to authenticated
  using (
    public.is_circle_member(circle_id)
    and exists (
      select 1
      from public.messages m
      where m.id = message_reactions.message_id
        and m.circle_id = message_reactions.circle_id
        and (
          m.receiver_id is null
          or m.sender_id = auth.uid()
          or m.receiver_id = auth.uid()
        )
    )
  );

drop policy if exists "Reactions: circle members can insert own" on public.message_reactions;
create policy "Reactions: circle members can insert own"
  on public.message_reactions for insert
  to authenticated
  with check (
    public.is_circle_member(circle_id)
    and user_id = auth.uid()
    and exists (
      select 1
      from public.messages m
      where m.id = message_reactions.message_id
        and m.circle_id = message_reactions.circle_id
        and (
          m.receiver_id is null
          or m.sender_id = auth.uid()
          or m.receiver_id = auth.uid()
        )
    )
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

-- ============================================================================
-- 5. AUDITED & TIGHTENED RLS: `public.call_sessions` & `public.call_ice_candidates`
-- ============================================================================
alter table public.call_sessions enable row level security;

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
    caller_id = auth.uid()
    and callee_id <> auth.uid()
    and public.is_circle_member(circle_id)
    and exists (
      select 1
      from public.circle_members cm
      where cm.circle_id = call_sessions.circle_id
        and cm.user_id = call_sessions.callee_id
    )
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

alter table public.call_ice_candidates enable row level security;

drop policy if exists "ICE candidates: participants can view" on public.call_ice_candidates;
create policy "ICE candidates: participants can view"
  on public.call_ice_candidates for select
  to authenticated
  using (
    exists (
      select 1
      from public.call_sessions cs
      where cs.id = call_id
        and public.is_circle_member(cs.circle_id)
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
        and public.is_circle_member(cs.circle_id)
        and (cs.caller_id = auth.uid() or cs.callee_id = auth.uid())
    )
  );
