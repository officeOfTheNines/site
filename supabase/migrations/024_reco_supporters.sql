-- ===========================================================================
-- STEP 24: who supported which reco, for the map's "My club members" filter
-- ===========================================================================
--
-- Run once in the Supabase SQL Editor, after 023. Safe to run again. Adds one read-only function;
-- nothing existing is changed or deleted.
--
-- reco_supporters(): for every support the caller may see (the same rule as reco_supports_list: the
-- reco it supports is visible to the caller), the reco, its restaurant and the supporter's id. Only
-- supporters who are visible members (or the caller) are returned, as in reco_supports_list; no names,
-- notes, dates or photos. The map uses it so that "My club members: X" also shows the restaurants X
-- supported.

begin;

create or replace function public.reco_supporters()
returns table (reco_id uuid, venue_id uuid, supporter_id uuid)
language sql
stable
security definer
set search_path = ''
as $$
  select s.reco_id, c.venue_id, s.profile_id
  from public.reco_supports s
  join public.reco_comments c on c.id = s.reco_id
  where public.has_any_access()
    and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id)
    and (public.is_visible_member(s.profile_id) or s.profile_id = public.current_profile_id());
$$;

revoke execute on function public.reco_supporters() from public, anon;
grant execute on function public.reco_supporters() to authenticated;

commit;

notify pgrst, 'reload schema';
