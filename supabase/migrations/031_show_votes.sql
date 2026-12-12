-- ===========================================================================
-- STEP 31: "Show votes" on the admin Ratings screen
-- ===========================================================================
--
-- Run once in the Supabase SQL Editor, after 030. Safe to run again. Nothing is deleted or changed.
--
-- admin_dinner_votes(dinner): every vote of the dinner, one row per vote number with its scores
-- ({"food": 8, "wine": 7.5, ...}), in vote-number order. Admins of the dinner's club and super admins,
-- at any time (decided by JB: shown on demand, anonymity kept simple). Never a member's name.

begin;

create or replace function public.admin_dinner_votes(p_event uuid)
returns table (code text, scores jsonb)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  club integer := public.club_event_club(p_event);
begin
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can see its votes.' using errcode = '42501';
  end if;
  return query
  select b.code, jsonb_object_agg(b.category, b.score)
  from public.dinner_ballots b
  where b.event_id = p_event
  group by b.code
  order by b.code;
end;
$$;

revoke execute on function public.admin_dinner_votes(uuid) from public, anon;
grant execute on function public.admin_dinner_votes(uuid) to authenticated;

commit;
