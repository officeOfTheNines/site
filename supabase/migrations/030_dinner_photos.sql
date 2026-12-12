-- ===========================================================================
-- STEP 30: dinner photos
-- ===========================================================================
--
-- Run once in the Supabase SQL Editor, after 029. Safe to run again. Only adds things.
--
-- Admins of a club (and super admins) add photos to that club's dinners (dated today or earlier). Only
-- members of the club where the dinner happened (and super admins) see them: not partner clubs, not
-- other clubs, not former members, not signed-out visitors.
--
-- Files: private bucket "dinner-photos", at <club slug>/<dinner id>/<random id>.jpg. The page re-draws each
-- picture on a canvas before upload (no camera data, no location), at most 1600 px, as a JPEG.
-- Storage rules read the club and the dinner from the path: a path whose dinner is not in that club
-- matches nobody.
-- Rows: club_event_photos (dinner, path, caption up to 200 characters, position; the first is the cover),
-- at most 30 per dinner. No grants: only the functions below.
--
--   dinner_photos(dinner)                          members of the dinner's club: id, path, caption, position
--   admin_add_dinner_photo(dinner, path, caption)  after the file is uploaded; returns the new row
--   admin_update_dinner_photo(id, caption, position)
--                                                  caption (null = keep) and/or move to a position (0 = first)
--   admin_delete_dinner_photo(id)                  deletes the row, returns the path (the page deletes the file)

begin;

-- ---------------------------------------------------------------------------
-- 1. Bucket and storage rules
-- ---------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('dinner-photos', 'dinner-photos', false, 5242880, array['image/jpeg'])
on conflict (id) do update
  set public = false,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

-- 'nines/<dinner id>/<id>.jpg' -> the club, when the slug is that club's and the dinner is one of its
-- dinners; null otherwise (never an error).
create or replace function public.dinner_photo_club(p_path text)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select c.id
  from public.clubs c
  join public.club_events e on e.club_id = c.id
  where p_path ~ '^[a-z0-9-]+/[0-9a-f-]{36}/[0-9a-f-]{36}\.jpg$'
    and c.slug = split_part(p_path, '/', 1)
    and e.id::text = split_part(p_path, '/', 2);
$$;

drop policy if exists "dinner photos: club members view"  on storage.objects;
drop policy if exists "dinner photos: club admins add"    on storage.objects;
drop policy if exists "dinner photos: club admins change" on storage.objects;
drop policy if exists "dinner photos: club admins delete" on storage.objects;

create policy "dinner photos: club members view" on storage.objects
  for select to authenticated
  using (bucket_id = 'dinner-photos' and public.is_member(public.dinner_photo_club(name)));

create policy "dinner photos: club admins add" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'dinner-photos' and public.is_admin(public.dinner_photo_club(name)));

create policy "dinner photos: club admins change" on storage.objects
  for update to authenticated
  using (bucket_id = 'dinner-photos' and public.is_admin(public.dinner_photo_club(name)))
  with check (bucket_id = 'dinner-photos' and public.is_admin(public.dinner_photo_club(name)));

create policy "dinner photos: club admins delete" on storage.objects
  for delete to authenticated
  using (bucket_id = 'dinner-photos' and public.is_admin(public.dinner_photo_club(name)));

-- ---------------------------------------------------------------------------
-- 2. The photos of a dinner
-- ---------------------------------------------------------------------------
create table if not exists public.club_event_photos (
  id          uuid primary key default gen_random_uuid(),
  event_id    uuid not null references public.club_events (id) on delete cascade,
  path        text not null unique,
  caption     text,
  position    smallint not null default 0,
  added_by    uuid references public.profiles (id) on delete set null,
  created_at  timestamptz not null default now(),
  constraint club_event_photos_caption check (caption is null or char_length(caption) <= 200),
  constraint club_event_photos_path check (path ~ '^[a-z0-9-]+/[0-9a-f-]{36}/[0-9a-f-]{36}\.jpg$')
);
create index if not exists club_event_photos_event_idx on public.club_event_photos (event_id, position);
alter table public.club_event_photos enable row level security;
revoke all on table public.club_event_photos from public, anon, authenticated;

-- positions 0, 1, 2... in the current order (internal)
create or replace function public.dinner_photos_renumber(p_event uuid)
returns void
language sql
volatile
security definer
set search_path = ''
as $$
  update public.club_event_photos p set position = x.rn
  from (select id, (row_number() over (order by position, created_at, id) - 1)::smallint as rn
        from public.club_event_photos where event_id = p_event) x
  where p.id = x.id and p.position is distinct from x.rn;
$$;

create or replace function public.dinner_photos(p_event uuid)
returns table (id uuid, path text, caption text, "position" smallint)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  club integer := public.club_event_club(p_event);
begin
  if club is null or not public.is_member(club) then
    return;
  end if;
  return query
  select p.id, p.path, p.caption, p.position
  from public.club_event_photos p
  where p.event_id = p_event
  order by p.position, p.created_at, p.id;
end;
$$;

-- After the page has uploaded the file to <club slug>/<dinner id>/<id>.jpg.
create or replace function public.admin_add_dinner_photo(p_event uuid, p_path text, p_caption text default null)
returns table (id uuid, path text, caption text, "position" smallint)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  club integer;
  ev_date date;
  today date;
  slug text;
  n integer;
  cap text := nullif(btrim(coalesce(p_caption, '')), '');
  new_id uuid;
begin
  select e.club_id, e.event_date, (now() at time zone c.timezone)::date, c.slug into club, ev_date, today, slug
  from public.club_events e join public.clubs c on c.id = e.club_id
  where e.id = p_event
  for update of e;
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can add photos to its dinners.' using errcode = '42501';
  end if;
  if ev_date is null or ev_date > today then
    raise exception 'Photos can be added from the day of the dinner.' using errcode = '22023';
  end if;
  if p_path is null or p_path !~ ('^' || slug || '/' || p_event::text || '/[0-9a-f-]{36}\.jpg$') then
    raise exception 'That photo is not in this dinner''s folder.' using errcode = '22023';
  end if;
  if not exists (select 1 from storage.objects o where o.bucket_id = 'dinner-photos' and o.name = p_path) then
    raise exception 'The photo file was not found. Please upload it again.' using errcode = 'P0002';
  end if;
  if char_length(coalesce(cap, '')) > 200 then
    raise exception 'A caption can have up to 200 characters.' using errcode = '22023';
  end if;
  select count(*)::integer into n from public.club_event_photos p where p.event_id = p_event;
  if n >= 30 then
    raise exception 'A dinner can have up to 30 photos.' using errcode = '22023';
  end if;
  insert into public.club_event_photos (event_id, path, caption, position, added_by)
  values (p_event, p_path, cap, n, public.current_profile_id())
  returning club_event_photos.id into new_id;
  return query select p.id, p.path, p.caption, p.position from public.club_event_photos p where p.id = new_id;
end;
$$;

-- Caption (null = keep; '' = remove) and/or position (null = keep; 0 = first, the cover).
create or replace function public.admin_update_dinner_photo(p_id uuid, p_caption text default null, p_position integer default null)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  ev uuid;
  n integer;
  target integer;
  cap text;
begin
  select p.event_id into ev from public.club_event_photos p where p.id = p_id;
  if ev is null or not public.is_admin(public.club_event_club(ev)) then
    raise exception 'Only admins of this club can change its dinner photos.' using errcode = '42501';
  end if;
  perform 1 from public.club_events e where e.id = ev for update;
  if p_caption is not null then
    cap := nullif(btrim(p_caption), '');
    if char_length(coalesce(cap, '')) > 200 then
      raise exception 'A caption can have up to 200 characters.' using errcode = '22023';
    end if;
    update public.club_event_photos set caption = cap where id = p_id;
  end if;
  if p_position is not null then
    perform public.dinner_photos_renumber(ev);
    select count(*)::integer into n from public.club_event_photos where event_id = ev;
    target := greatest(0, least(p_position, n - 1));
    -- take it out, shift the others, put it back at the target
    update public.club_event_photos set position = -1 where id = p_id;
    perform public.dinner_photos_renumber(ev);   -- it is now 0, the others 1..n-1
    update public.club_event_photos set position = position - 1 where event_id = ev and id <> p_id and position <= target;
    update public.club_event_photos set position = target where id = p_id;
  end if;
end;
$$;

create or replace function public.admin_delete_dinner_photo(p_id uuid)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  ev uuid;
  file text;
begin
  select p.event_id, p.path into ev, file from public.club_event_photos p where p.id = p_id;
  if ev is null or not public.is_admin(public.club_event_club(ev)) then
    raise exception 'Only admins of this club can change its dinner photos.' using errcode = '42501';
  end if;
  perform 1 from public.club_events e where e.id = ev for update;
  delete from public.club_event_photos where id = p_id;
  perform public.dinner_photos_renumber(ev);
  return file;
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Grants
-- ---------------------------------------------------------------------------
revoke execute on function public.dinner_photo_club(text)                         from public, anon;
revoke execute on function public.dinner_photos_renumber(uuid)                    from public, anon, authenticated;
revoke execute on function public.dinner_photos(uuid)                             from public, anon;
revoke execute on function public.admin_add_dinner_photo(uuid, text, text)        from public, anon;
revoke execute on function public.admin_update_dinner_photo(uuid, text, integer)  from public, anon;
revoke execute on function public.admin_delete_dinner_photo(uuid)                 from public, anon;
grant execute on function public.dinner_photo_club(text)                          to authenticated;   -- used by the storage rules
grant execute on function public.dinner_photos(uuid)                              to authenticated;
grant execute on function public.admin_add_dinner_photo(uuid, text, text)         to authenticated;
grant execute on function public.admin_update_dinner_photo(uuid, text, integer)   to authenticated;
grant execute on function public.admin_delete_dinner_photo(uuid)                  to authenticated;

commit;

notify pgrst, 'reload schema';
