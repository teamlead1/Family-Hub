-- Family Hub — Group Info (Description, Group Avatar, Admin Roles & Storage RLS)
-- Run this in the Supabase SQL Editor for project: https://lroziabydnvjfpyfabaw.supabase.co

-- ============================================================================
-- 1. ADD GROUP METADATA COLUMNS (`public.circles`)
-- ============================================================================
alter table public.circles
  add column if not exists description text,
  add column if not exists avatar_url text;

grant update on public.circles to authenticated;
grant update on public.circle_members to authenticated;

-- ============================================================================
-- 2. ADMIN-ONLY UPDATE POLICY ON `public.circles`
-- ============================================================================
drop policy if exists "Circles: update by admin" on public.circles;
create policy "Circles: update by admin"
  on public.circles for update
  to authenticated
  using (public.is_circle_admin(id))
  with check (public.is_circle_admin(id));

-- ============================================================================
-- 3. ADMIN ROLE PROMOTION / DEMOTION POLICY ON `public.circle_members`
-- ============================================================================
drop policy if exists "Circle members: admins can update roles" on public.circle_members;
create policy "Circle members: admins can update roles"
  on public.circle_members for update
  to authenticated
  using (public.is_circle_admin(circle_id))
  with check (
    public.is_circle_admin(circle_id)
    and role in ('admin', 'member')
  );

-- ============================================================================
-- 4. STORAGE RLS FOR GROUP AVATARS (`avatars/circles/<circle_id>/*`)
-- ============================================================================
drop policy if exists "Circle avatars: members can view" on storage.objects;
create policy "Circle avatars: members can view"
  on storage.objects for select
  to authenticated
  using (
    bucket_id = 'avatars'
    and (storage.foldername(name))[1] = 'circles'
    and (storage.foldername(name))[2] ~* '^[0-9a-f-]{36}$'
    and public.is_circle_member(((storage.foldername(name))[2])::uuid)
  );

drop policy if exists "Circle avatars: admins can upload" on storage.objects;
create policy "Circle avatars: admins can upload"
  on storage.objects for insert
  to authenticated
  with check (
    bucket_id = 'avatars'
    and (storage.foldername(name))[1] = 'circles'
    and (storage.foldername(name))[2] ~* '^[0-9a-f-]{36}$'
    and public.is_circle_admin(((storage.foldername(name))[2])::uuid)
  );

drop policy if exists "Circle avatars: admins can update" on storage.objects;
create policy "Circle avatars: admins can update"
  on storage.objects for update
  to authenticated
  using (
    bucket_id = 'avatars'
    and (storage.foldername(name))[1] = 'circles'
    and (storage.foldername(name))[2] ~* '^[0-9a-f-]{36}$'
    and public.is_circle_admin(((storage.foldername(name))[2])::uuid)
  )
  with check (
    bucket_id = 'avatars'
    and (storage.foldername(name))[1] = 'circles'
    and (storage.foldername(name))[2] ~* '^[0-9a-f-]{36}$'
    and public.is_circle_admin(((storage.foldername(name))[2])::uuid)
  );

drop policy if exists "Circle avatars: admins can delete" on storage.objects;
create policy "Circle avatars: admins can delete"
  on storage.objects for delete
  to authenticated
  using (
    bucket_id = 'avatars'
    and (storage.foldername(name))[1] = 'circles'
    and (storage.foldername(name))[2] ~* '^[0-9a-f-]{36}$'
    and public.is_circle_admin(((storage.foldername(name))[2])::uuid)
  );
