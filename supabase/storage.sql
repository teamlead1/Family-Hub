-- Family Hub — Private Chat Media Storage Bucket & RLS Policies
-- Run this in the Supabase SQL Editor for project: https://lroziabydnvjfpyfabaw.supabase.co

-- 1. Create private bucket `chat-media` (5 MB limit, images only)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'chat-media',
  'chat-media',
  false,
  5242880,
  array['image/jpeg', 'image/png', 'image/webp']
)
on conflict (id) do update
set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

-- 2. Storage RLS policies scoped to circle membership
-- Expected path format: {circle_id}/{sender_id}/{timestamp}.jpg

drop policy if exists "Chat media: circle members can view" on storage.objects;
create policy "Chat media: circle members can view"
  on storage.objects for select
  to authenticated
  using (
    bucket_id = 'chat-media'
    and (storage.foldername(name))[1] ~* '^[0-9a-f-]{36}$'
    and public.is_circle_member(((storage.foldername(name))[1])::uuid)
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
create policy "Chat media: senders can delete own"
  on storage.objects for delete
  to authenticated
  using (
    bucket_id = 'chat-media'
    and (storage.foldername(name))[2] = auth.uid()::text
  );
