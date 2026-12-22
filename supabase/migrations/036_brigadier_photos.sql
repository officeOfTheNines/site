-- 036: a dinner's brigadiers can add photos to it (their own dinner only), caption and order them, and
-- delete the photos they added. Admins keep every right they had (step 30). Members still only view.
-- Safe to run more than once. Nothing is deleted.

-- 1. Is the signed-in member one of this dinner's brigadiers? (a member of its club, in its brigadier group)
create or replace function public.i_am_dinner_brigadier(p_event uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(public.is_member(public.club_event_club(p_event))
                  and public.is_dinner_brigadier(p_event, public.current_profile_id()), false);
$$;

-- '<club slug>/<dinner id>/<id>.jpg' -> the dinner, when it is one of that club's dinners (null otherwise)
create or replace function public.dinner_photo_event(p_path text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select e.id
  from public.clubs c
  join public.club_events e on e.club_id = c.id
  where p_path ~ '^[a-z0-9-]+/[0-9a-f-]{36}/[0-9a-f-]{36}\.jpg$'
    and c.slug = split_part(p_path, '/', 1)
    and e.id::text = split_part(p_path, '/', 2);
$$;

-- is this file one of a dinner's photos? (the storage rules cannot read club_event_photos themselves)
create or replace function public.dinner_photo_listed(p_path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.club_event_photos p where p.path = p_path);
$$;

-- 2. Storage: a brigadier uploads to their dinner's folder, and removes a file there only once it is no
-- longer one of the dinner's photos (after admin_delete_dinner_photo, or when recording it failed).
-- The admin rules (step 30) are unchanged.
drop policy if exists "dinner photos: brigadiers add"    on storage.objects;
drop policy if exists "dinner photos: brigadiers delete" on storage.objects;
create policy "dinner photos: brigadiers add" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'dinner-photos' and public.i_am_dinner_brigadier(public.dinner_photo_event(name)));
create policy "dinner photos: brigadiers delete" on storage.objects
  for delete to authenticated
  using (bucket_id = 'dinner-photos' and public.i_am_dinner_brigadier(public.dinner_photo_event(name))
         and not public.dinner_photo_listed(name));

-- 3. What the signed-in member may do with a dinner's photos: can_add (admin of its club, or one of its
-- brigadiers, from the day of the dinner), is_admin, and mine (the photos they added).
create or replace function public.dinner_photo_rights(p_event uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  club integer := public.club_event_club(p_event);
  admin boolean;
  brig boolean;
  started boolean;
begin
  if club is null or not public.is_member(club) then
    return jsonb_build_object('can_add', false, 'is_admin', false, 'is_brigadier', false, 'mine', '[]'::jsonb);
  end if;
  admin := public.is_admin(club);
  brig := public.i_am_dinner_brigadier(p_event);
  select e.event_date <= (now() at time zone c.timezone)::date into started
  from public.club_events e join public.clubs c on c.id = e.club_id where e.id = p_event;
  return jsonb_build_object(
    'can_add', coalesce(started, false) and (admin or brig),
    'is_admin', admin, 'is_brigadier', brig,
    'mine', coalesce((select jsonb_agg(p.id) from public.club_event_photos p
                      where p.event_id = p_event and p.added_by = public.current_profile_id()), '[]'::jsonb));
end;
$$;

-- the club's dinners (from the day of the dinner) where the signed-in member is a brigadier: their dinner
-- cards on the map get "Add photos"
create or replace function public.my_brigadier_dinners(p_club integer)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select e.id
  from public.club_events e
  join public.clubs c on c.id = e.club_id
  join public.brigadier_group_members m on m.group_id = e.brigadier_group_id
  where e.club_id = p_club and public.is_member(p_club)
    and m.profile_id = public.current_profile_id()
    and e.event_date <= (now() at time zone c.timezone)::date;
$$;

-- 4. Add / caption and order / delete: admins of the club, or the dinner's brigadiers
--    (brigadiers delete only the photos they added)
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
  if club is null or not (public.is_admin(club) or public.i_am_dinner_brigadier(p_event)) then
    raise exception 'Only admins of this club and the dinner''s brigadiers can add photos to it.' using errcode = '42501';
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
  if ev is null or not (public.is_admin(public.club_event_club(ev)) or public.i_am_dinner_brigadier(ev)) then
    raise exception 'Only admins of this club and the dinner''s brigadiers can change its photos.' using errcode = '42501';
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
  owner uuid;
begin
  select p.event_id, p.path, p.added_by into ev, file, owner from public.club_event_photos p where p.id = p_id;
  -- brigadiers: only the photos they added
  if ev is null or not (public.is_admin(public.club_event_club(ev))
                        or (public.i_am_dinner_brigadier(ev) and owner = public.current_profile_id())) then
    raise exception 'Only admins of this club can delete this photo (brigadiers: the photos they added).' using errcode = '42501';
  end if;
  perform 1 from public.club_events e where e.id = ev for update;
  delete from public.club_event_photos where id = p_id;
  perform public.dinner_photos_renumber(ev);
  return file;
end;
$$;

revoke execute on function public.i_am_dinner_brigadier(uuid)  from public, anon;
revoke execute on function public.dinner_photo_event(text)     from public, anon;
revoke execute on function public.dinner_photo_listed(text)    from public, anon;
revoke execute on function public.dinner_photo_rights(uuid)    from public, anon;
revoke execute on function public.my_brigadier_dinners(integer) from public, anon;
grant execute on function public.i_am_dinner_brigadier(uuid)   to authenticated;
grant execute on function public.dinner_photo_event(text)      to authenticated;   -- used by the storage rules
grant execute on function public.dinner_photo_listed(text)     to authenticated;   -- used by the storage rules
grant execute on function public.dinner_photo_rights(uuid)     to authenticated;
grant execute on function public.my_brigadier_dinners(integer) to authenticated;
