-- Family Hub — WhatsApp-Style Video Relay (50 MB Limit + Receipt Cleanup)
-- Run this in the Supabase SQL Editor for project: https://lroziabydnvjfpyfabaw.supabase.co

-- 1. Raise `chat-media` bucket limit from 25 MB to 50 MB (Supabase Free Plan max)
update storage.buckets
set
  file_size_limit = 52428800,
  allowed_mime_types = null
where id = 'chat-media';

-- 2. Track per-recipient local download acknowledgments and cloud cleanup timestamp
alter table public.messages
  add column if not exists media_downloaded_by uuid[] not null default '{}',
  add column if not exists media_purged_at timestamptz;

-- 3. Allow either the sender or the final recipient (once all recipients downloaded)
--    to delete the temporary object from `chat-media`
drop policy if exists "Chat media: senders can delete own" on storage.objects;
drop policy if exists "Chat media: authorized cleanup or sender delete" on storage.objects;
create policy "Chat media: authorized cleanup or sender delete"
  on storage.objects for delete
  to authenticated
  using (
    bucket_id = 'chat-media'
    and (
      (storage.foldername(name))[2] = auth.uid()::text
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

-- 4. Record that the current recipient saved the media locally and report whether
--    all intended recipients now have a local copy (`should_purge = true`)
create or replace function public.acknowledge_media_download(p_message_id uuid)
returns table (
  should_purge boolean,
  storage_path text
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_msg public.messages%rowtype;
  v_downloaded uuid[];
  v_purge boolean := false;
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  select * into v_msg
  from public.messages
  where id = p_message_id;

  if not found then
    return query select false, null::text;
    return;
  end if;

  if not public.is_circle_member(v_msg.circle_id) then
    raise exception 'Not a circle member';
  end if;

  if v_msg.receiver_id is not null
     and v_msg.receiver_id <> v_uid
     and v_msg.sender_id <> v_uid then
    raise exception 'Not authorized for this message';
  end if;

  if v_uid = v_msg.sender_id
     or v_msg.attachment_type <> 'video'
     or v_msg.image_url is null
     or v_msg.media_purged_at is not null then
    return query select false, v_msg.image_url;
    return;
  end if;

  update public.messages
  set media_downloaded_by = array_append(media_downloaded_by, v_uid)
  where id = p_message_id
    and not (v_uid = any(media_downloaded_by))
  returning media_downloaded_by into v_downloaded;

  if v_downloaded is null then
    select media_downloaded_by into v_downloaded
    from public.messages
    where id = p_message_id;
  end if;

  if v_msg.receiver_id is not null then
    v_purge := (v_msg.receiver_id = v_uid);
  else
    v_purge := coalesce(array_length(v_downloaded, 1), 0) > 0
      and not exists (
        select 1
        from public.circle_members cm
        where cm.circle_id = v_msg.circle_id
          and cm.user_id <> v_msg.sender_id
          and not (cm.user_id = any(v_downloaded))
      );
  end if;

  return query select v_purge, v_msg.image_url;
end;
$$;

grant execute on function public.acknowledge_media_download(uuid) to authenticated;

-- 5. Mark a message's temporary cloud file as purged after storage removal
create or replace function public.mark_media_purged(p_message_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_msg public.messages%rowtype;
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  select * into v_msg
  from public.messages
  where id = p_message_id;

  if not found or v_msg.media_purged_at is not null then
    return;
  end if;

  if not public.is_circle_member(v_msg.circle_id) then
    raise exception 'Not a circle member';
  end if;

  if v_msg.receiver_id is not null and v_msg.receiver_id <> v_uid then
    return;
  end if;

  if v_msg.receiver_id is null then
    if coalesce(array_length(v_msg.media_downloaded_by, 1), 0) = 0
       or exists (
         select 1
         from public.circle_members cm
         where cm.circle_id = v_msg.circle_id
           and cm.user_id <> v_msg.sender_id
           and not (cm.user_id = any(v_msg.media_downloaded_by))
       ) then
      return;
    end if;
  end if;

  update public.messages
  set media_purged_at = now()
  where id = p_message_id
    and media_purged_at is null;
end;
$$;

grant execute on function public.mark_media_purged(uuid) to authenticated;
