-- Family Hub — Profile Avatars Storage Bucket & Circle Member Delete Policies
-- Run this in the Supabase SQL Editor for project: https://lroziabydnvjfpyfabaw.supabase.co

-- 1. Create public bucket `avatars` (2 MB limit, images only)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'avatars',
  'avatars',
  true,
  2097152,
  array['image/jpeg', 'image/png', 'image/webp']
)
on conflict (id) do update
set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

-- 2. Storage RLS policies for `avatars`
-- Expected path format: {user_id}/avatar.jpg

drop policy if exists "Avatars: authenticated users can view" on storage.objects;
create policy "Avatars: authenticated users can view"
  on storage.objects for select
  to authenticated
  using (bucket_id = 'avatars');

drop policy if exists "Avatars: users can upload own avatar" on storage.objects;
create policy "Avatars: users can upload own avatar"
  on storage.objects for insert
  to authenticated
  with check (
    bucket_id = 'avatars'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

drop policy if exists "Avatars: users can update own avatar" on storage.objects;
create policy "Avatars: users can update own avatar"
  on storage.objects for update
  to authenticated
  using (
    bucket_id = 'avatars'
    and (storage.foldername(name))[1] = auth.uid()::text
  )
  with check (
    bucket_id = 'avatars'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

drop policy if exists "Avatars: users can delete own avatar" on storage.objects;
create policy "Avatars: users can delete own avatar"
  on storage.objects for delete
  to authenticated
  using (
    bucket_id = 'avatars'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

-- 3. Ensure `circle_members` DELETE RLS allows leaving or admin removal
drop policy if exists "Circle members: leave or admin remove" on public.circle_members;
create policy "Circle members: leave or admin remove"
  on public.circle_members for delete
  to authenticated
  using (
    user_id = auth.uid()
    or public.is_circle_admin(circle_id)
  );
