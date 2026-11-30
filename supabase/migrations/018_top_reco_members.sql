-- ===========================================================================
-- STEP 18: the members with the most recos (home page "Members" tile)
-- ===========================================================================
--
-- Run once in the Supabase SQL Editor, after 017. Safe to run again. Adds one function; no table is
-- changed and no data is written.
--
-- top_reco_members(club, how_many default 3): for members of that club only, the club's current members
-- (listed card + access) with the most recos, most first (ties: by name). Returns their display name,
-- photo path and count only. Counts recos that other members can see (visibility 'everyone' or 'club');
-- "Only me" recos are never counted, so a private reco cannot show up even as a number. Members with no
-- reco are left out. Everyone else (other club, not signed in) gets nothing.

begin;

create or replace function public.top_reco_members(p_club integer, p_limit integer default 3)
returns table (
  profile_id    uuid,
  display_name  text,
  photo_path    text,
  reco_count    integer
)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id, p.display_name, coalesce(cp.override_photo_path, p.photo_path), count(c.id)::integer
  from public.club_profiles cp
  join public.profiles p on p.id = cp.profile_id
  join public.reco_comments c on c.profile_id = p.id and c.visibility <> 'me'
  where public.is_member(p_club)
    and cp.club_id = p_club
    and cp.listed
    and exists (select 1 from public.club_access a where a.club_id = p_club and a.email = p.email)
  group by p.id, p.display_name, cp.override_photo_path, p.photo_path
  order by count(c.id) desc, lower(p.display_name)
  limit least(greatest(coalesce(p_limit, 3), 1), 10);
$$;

revoke execute on function public.top_reco_members(integer, integer) from public, anon;
grant execute on function public.top_reco_members(integer, integer) to authenticated;

commit;

notify pgrst, 'reload schema';
