-- ===========================================================================
-- STEP 29: "Load ratings from votes" on the admin Ratings form
-- ===========================================================================
--
-- Run once in the Supabase SQL Editor, after 028. Safe to run again. Nothing is deleted or changed.
--
-- admin_vote_averages(dinner): the average of each criterion over the dinner's votes (2 decimals) and
-- the number of votes, for admins of the dinner's club and super admins. Nothing is saved: the form
-- shows the averages, the admin can change any of them and saves with admin_save_ratings as usual.
-- At least 3 votes, as for closing (fewer would show one member's vote).

begin;

create or replace function public.admin_vote_averages(p_event uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  club integer := public.club_event_club(p_event);
  ballots integer;
begin
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can see its ratings.' using errcode = '42501';
  end if;
  select count(distinct b.code)::integer into ballots from public.dinner_ballots b where b.event_id = p_event;
  if ballots < 3 then
    raise exception 'At least 3 votes are needed to load averages (% so far).', ballots using errcode = '22023';
  end if;
  return jsonb_build_object('ballot_count', ballots, 'averages', public.dinner_ballot_averages(p_event));
end;
$$;

revoke execute on function public.admin_vote_averages(uuid) from public, anon;
grant execute on function public.admin_vote_averages(uuid) to authenticated;

commit;
