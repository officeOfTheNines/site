-- ===========================================================================
-- STEP 22: "Support reco" (supports) on the map, support photos, map settings for super admins
-- ===========================================================================
--
-- Run once in the Supabase SQL Editor, after 021. Safe to run again. Nothing existing is deleted or
-- changed except who can read the supporter id column (see 1).
--
-- 1. Who supported a reco is shown the way reco authors are: a short name ("Jean-Baptiste S."), with a
--    link only for visible members. So members no longer read reco_supports.profile_id directly (the
--    same rule as reco_comments.profile_id); reco_supports_list(venue) gives the list.
--    When they went is a quick pick: today (that date), this month, this year, or before that. visited_when
--    says which; visited_on holds the day, the 1st of the month, the 1st of January, or nothing (before
--    that). The score does not use this date (it counts from the reco, or from when the support was added).
-- 2. A PRIVATE storage bucket "reco-photos" for support photos, at supports/<random id>.jpg. A photo is
--    seen by whoever can see the reco it supports (the same rule as the support itself), and by the
--    person who uploaded it. Members upload only into supports/; only the uploader can delete.
-- 3. admin_set_reco_settings(...): super admins change the map and score settings (reco_settings) from
--    the Admin page. Everyone else is refused.

begin;

-- ---------------------------------------------------------------------------
-- 1. Supporters: read through reco_supports_list() only
-- ---------------------------------------------------------------------------
revoke select on table public.reco_supports from authenticated;
-- the supporter is always the member who adds the support
alter table public.reco_supports alter column profile_id set default public.current_profile_id();
-- when they went: today / this month / this year / before that
alter table public.reco_supports add column if not exists visited_when text not null default 'day';
alter table public.reco_supports alter column visited_on drop not null;
alter table public.reco_supports drop constraint if exists reco_supports_visited_when;
alter table public.reco_supports add constraint reco_supports_visited_when check (
  (visited_when = 'day'     and visited_on is not null) or
  (visited_when = 'month'   and visited_on is not null and extract(day from visited_on) = 1) or
  (visited_when = 'year'    and visited_on is not null and extract(month from visited_on) = 1 and extract(day from visited_on) = 1) or
  (visited_when = 'earlier' and visited_on is null));
grant insert (visited_when) on table public.reco_supports to authenticated;
grant update (visited_when) on table public.reco_supports to authenticated;
grant select (id, reco_id, visited_on, visited_when, note, photo_path, tags, created_at) on table public.reco_supports to authenticated;

-- the supports on one restaurant's recos that the viewer may see, newest visit first
drop function if exists public.reco_supports_list(uuid);
create or replace function public.reco_supports_list(p_venue uuid)
returns table (
  id            uuid,
  reco_id       uuid,
  visited_on    date,          -- null when visited_when = 'earlier'
  visited_when  text,          -- day | month | year | earlier
  note          text,
  photo_path    text,
  tags          text[],
  created_at    timestamptz,
  author_label  text,          -- "Jean-Baptiste S."
  author_id     uuid,          -- null unless the supporter is a visible member (or the viewer)
  is_mine       boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select s.id, s.reco_id, s.visited_on, s.visited_when, s.note, s.photo_path, s.tags, s.created_at,
         public.reco_author_label(pr.display_name),
         case when public.is_visible_member(s.profile_id) or s.profile_id = public.current_profile_id()
              then s.profile_id end,
         coalesce(s.profile_id = public.current_profile_id(), false)
  from public.reco_supports s
  join public.reco_comments c on c.id = s.reco_id
  left join public.profiles pr on pr.id = s.profile_id
  where public.has_any_access()
    and c.venue_id = p_venue
    and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id)
  order by s.visited_on desc nulls last, s.created_at desc;
$$;

-- ---------------------------------------------------------------------------
-- 2. Support photos: private bucket, seen with the support
-- ---------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('reco-photos', 'reco-photos', false, 2097152, array['image/jpeg'])
on conflict (id) do update
  set public = false,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

create or replace function public.can_see_support_photo(p_name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.reco_supports s
                 where s.photo_path = p_name and public.can_see_reco(s.reco_id));
$$;

drop policy if exists "reco photos: seen with the support" on storage.objects;
drop policy if exists "reco photos: members upload"        on storage.objects;
drop policy if exists "reco photos: uploader deletes"      on storage.objects;

create policy "reco photos: seen with the support" on storage.objects
  for select to authenticated
  using (bucket_id = 'reco-photos'
         and (owner_id = (select auth.uid())::text or public.can_see_support_photo(name)));

create policy "reco photos: members upload" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'reco-photos'
              and name ~ '^supports/[0-9a-f-]{36}\.jpg$'
              and (select public.current_profile_id()) is not null);

create policy "reco photos: uploader deletes" on storage.objects
  for delete to authenticated
  using (bucket_id = 'reco-photos' and owner_id = (select auth.uid())::text);

-- ---------------------------------------------------------------------------
-- 3. Map and score settings, changed by super admins
-- ---------------------------------------------------------------------------
-- Only the values given change (null = keep). Returns the settings after the change.
create or replace function public.admin_set_reco_settings(
  p_half_life_months numeric default null,
  p_support_weight   numeric default null,
  p_dinner_weight    numeric default null,
  p_score_floor      numeric default null,
  p_pin_spacing_px   integer default null,
  p_cell_px          integer default null,
  p_base_zoom        numeric default null
)
returns setof public.reco_settings
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_super_admin() then
    raise exception 'Only super admins can change the map settings.' using errcode = '42501';
  end if;
  return query
  update public.reco_settings set
    half_life_months = coalesce(p_half_life_months, half_life_months),
    support_weight   = coalesce(p_support_weight,   support_weight),
    dinner_weight    = coalesce(p_dinner_weight,    dinner_weight),
    score_floor      = coalesce(p_score_floor,      score_floor),
    pin_spacing_px   = coalesce(p_pin_spacing_px,   pin_spacing_px),
    cell_px          = coalesce(p_cell_px,          cell_px),
    base_zoom        = coalesce(p_base_zoom,        base_zoom)
  where id = 1
  returning *;
end;
$$;

revoke execute on function public.reco_supports_list(uuid)      from public, anon;
revoke execute on function public.can_see_support_photo(text)   from public, anon;
revoke execute on function public.admin_set_reco_settings(numeric, numeric, numeric, numeric, integer, integer, numeric) from public, anon;
grant execute on function public.reco_supports_list(uuid)       to authenticated;
grant execute on function public.can_see_support_photo(text)    to authenticated;
grant execute on function public.admin_set_reco_settings(numeric, numeric, numeric, numeric, integer, integer, numeric) to authenticated;

commit;

notify pgrst, 'reload schema';
