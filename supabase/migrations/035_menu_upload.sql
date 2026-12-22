-- 035: club admins upload a dinner's menu from the dinner dashboard.
-- Files go in the private "menus" bucket (step 10), in the club's folder: menus/<club slug>/<file>.
-- Members of the club still only read them, through links that expire. Nothing is deleted here.
-- Safe to run more than once.

-- 1. Storage: admins of the club (super admins: every club) add, replace and remove files in its folder.
drop policy if exists "menus: club admins upload"  on storage.objects;
drop policy if exists "menus: club admins replace" on storage.objects;
drop policy if exists "menus: club admins delete"  on storage.objects;
create policy "menus: club admins upload" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'menus' and public.is_admin(public.menu_club_from_path(name)));
create policy "menus: club admins replace" on storage.objects
  for update to authenticated
  using (bucket_id = 'menus' and public.is_admin(public.menu_club_from_path(name)))
  with check (bucket_id = 'menus' and public.is_admin(public.menu_club_from_path(name)));
create policy "menus: club admins delete" on storage.objects
  for delete to authenticated
  using (bucket_id = 'menus' and public.is_admin(public.menu_club_from_path(name)));

-- 2. The dinner's menu as the dashboard shows it: an https link, a path "menus/<club slug>/<file>", or null.
create or replace function public.admin_event_menu(p_event uuid)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  club integer := public.club_event_club(p_event);
begin
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can manage its menus.' using errcode = '42501';
  end if;
  return (select e.menu_url from public.club_events e where e.id = p_event);
end;
$$;

-- 3. Set or clear the dinner's menu. A file must be in the dinner's own club folder.
create or replace function public.admin_set_menu(p_event uuid, p_menu text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  club integer := public.club_event_club(p_event);
  slug text;
  m text := nullif(btrim(coalesce(p_menu, '')), '');
begin
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can manage its menus.' using errcode = '42501';
  end if;
  select c.slug into slug from public.clubs c where c.id = club;
  if m is not null and m !~ '^https://' and not (m like 'menus/' || slug || '/%' and m ~ '^menus/[a-z0-9-]+/[A-Za-z0-9._-]+\.(pdf|jpe?g|png|webp|heic)$') then
    raise exception 'The menu must be a file in this club''s folder or an https link.' using errcode = '22023';
  end if;
  update public.club_events set menu_url = m where id = p_event;
  return m;
end;
$$;

revoke execute on function public.admin_event_menu(uuid)     from public, anon;
revoke execute on function public.admin_set_menu(uuid, text) from public, anon;
grant execute on function public.admin_event_menu(uuid)      to authenticated;
grant execute on function public.admin_set_menu(uuid, text)  to authenticated;
