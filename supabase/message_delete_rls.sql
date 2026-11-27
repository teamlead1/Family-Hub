-- Family Hub — 5-Minute Message Delete RLS & Chat Media Cleanup Policies
-- Run this in the Supabase SQL Editor for project: https://lroziabydnvjfpyfabaw.supabase.co

-- 1. Enforce 5-minute delete window on `public.messages`
drop policy if exists "Messages: delete own" on public.messages;
create policy "Messages: delete own within 5 minutes"
  on public.messages for delete
  to authenticated
  using (
    sender_id = auth.uid()
    and created_at > (now() - interval '5 minutes')
  );

-- 2. Allow senders to remove their own uploaded photo from `chat-media`
drop policy if exists "Chat media: senders can delete own" on storage.objects;
create policy "Chat media: senders can delete own"
  on storage.objects for delete
  to authenticated
  using (
    bucket_id = 'chat-media'
    and (storage.foldername(name))[2] = auth.uid()::text
  );
