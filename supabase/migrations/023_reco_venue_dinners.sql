-- ===========================================================================
-- STEP 23: which clubs have dined at a restaurant on the Recos map (bronze pins)
-- ===========================================================================
--
-- Run once in the Supabase SQL Editor, after 022. Safe to run again. Only adds one read-only function;
-- nothing is changed or deleted.
--
-- reco_venue_dinners(): for every restaurant the member can see on the Recos map, the past dinners any
-- club held there: the club, its name and the MONTH (the 1st of that month, never the exact day).
-- The page colours a pin gold when one of the member's clubs dined there, bronze when only clubs the member
-- is not in did, and the card says "Dîner des Ronds dined here in May 2022" (no link to the other club's dinner).
-- Nothing else about the dinner (brigadiers, ratings, attendees, menu) is returned, and a restaurant the
-- member cannot see on the Recos map is never listed (can_see_reco_place), so this cannot be used to
-- browse another club's dinners.

begin;

create or replace function public.reco_venue_dinners()
returns table (venue_id uuid, club_id integer, club_name text, dined_month date)
language sql
stable
security definer
set search_path = ''
as $$
  select e.venue_id, e.club_id, cl.name, date_trunc('month', e.event_date)::date
  from public.club_events e
  join public.clubs cl on cl.id = e.club_id
  where public.has_any_access()
    and e.venue_id is not null
    and e.event_date < (now() at time zone cl.timezone)::date
    and public.can_see_reco_place(e.venue_id)
  group by 1, 2, 3, 4
  order by 4 desc;
$$;

revoke execute on function public.reco_venue_dinners() from public, anon;
grant execute on function public.reco_venue_dinners() to authenticated;

commit;

notify pgrst, 'reload schema';
