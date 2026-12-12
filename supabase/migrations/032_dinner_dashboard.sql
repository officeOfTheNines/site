-- ===========================================================================
-- STEP 32: the admin dinner dashboard (members/dinner-admin.html)
-- ===========================================================================
--
-- Run once in the Supabase SQL Editor, after 031. Safe to run again. No data is deleted.
--
-- 1. Brigadiers voting is a club setting
--    clubs.brigadiers_vote (default false: brigadiers do not vote on their own dinner, as today; The
--    Nines and Les Ronds stay false). admin_set_brigadiers_vote(club, on): admins of that club and super
--    admins. The four places that left brigadiers out (eligible voters, the vote screen, the list of
--    dinners a member can vote on, cast_dinner_vote) now leave them out only when the setting is false.
--
-- 2. Closing voting and saving ratings are separate
--    admin_set_voting(dinner, true) opens voting, also again after it was closed (reopening allowed).
--    admin_set_voting(dinner, false) closes it. Neither touches the ratings.
--    admin_close_voting(dinner, overwrite) only closes now (kept so an old open page still works).
--    admin_recompute_from_ballots is removed: only admin_save_ratings writes ratings now.
--    admin_vote_averages(dinner): no minimum any more (any number of votes, none gives {}).
--
-- 3. Admins add or delete a vote
--    admin_add_ballot(dinner, scores) -> '-1', '-2', ... (one more than the highest ever added for that
--    dinner, never reused; dinner_ballots.admin_added = true). admin_delete_ballot(dinner, code): a
--    member's vote or an added one; members' "voted" marks are not touched (a vote is never linked to a
--    member). Both are logged in dinner_ballot_log (dinner, add/delete, code, scores, admin, time).
--    admin_dinner_votes(dinner) now also returns admin_added.
--
-- 4. Ratings log: every save by an admin is logged (also when nothing changed), with matched_votes:
--    true when the saved figures equal the averages of the votes, false when not, null with no votes.
--
-- 5. admin_event_answers(dinner) now also returns each member's email (admins only, as before), for
--    "Copy their emails". admin_event_ratings(dinner) also returns brigadiers_vote and has_brigadiers.

begin;

-- ---------------------------------------------------------------------------
-- 1. Columns and tables
-- ---------------------------------------------------------------------------
alter table public.clubs add column if not exists brigadiers_vote boolean not null default false;
alter table public.club_events add column if not exists admin_votes_added integer not null default 0;
alter table public.dinner_ballots add column if not exists admin_added boolean not null default false;
alter table public.club_event_rating_log add column if not exists matched_votes boolean;

-- members' vote numbers XXXX-XXXX; votes added by an admin -1, -2, ...
alter table public.dinner_ballots drop constraint if exists dinner_ballots_code;
alter table public.dinner_ballots add constraint dinner_ballots_code check (
  (not admin_added and code ~ '^[A-HJKMNP-Z2-9]{4}-[A-HJKMNP-Z2-9]{4}$')
  or (admin_added and code ~ '^-[1-9][0-9]{0,5}$'));

create table if not exists public.dinner_ballot_log (
  id           bigint generated always as identity primary key,
  event_id     uuid not null references public.club_events (id) on delete cascade,
  action       text not null,
  code         text not null,
  admin_added  boolean not null,
  scores       jsonb not null,
  changed_by   uuid references public.profiles (id) on delete set null,
  changed_at   timestamptz not null default now(),
  constraint dinner_ballot_log_action check (action in ('add', 'delete'))
);
create index if not exists dinner_ballot_log_event_idx on public.dinner_ballot_log (event_id, changed_at desc);
alter table public.dinner_ballot_log enable row level security;
revoke all on table public.dinner_ballot_log from public, anon, authenticated;
grant select on table public.dinner_ballot_log to authenticated;
drop policy if exists dinner_ballot_log_admins on public.dinner_ballot_log;
create policy dinner_ballot_log_admins on public.dinner_ballot_log
  for select to authenticated
  using (public.is_admin(public.club_event_club(event_id)));

-- ---------------------------------------------------------------------------
-- 2. Brigadiers voting
-- ---------------------------------------------------------------------------

-- A brigadier of the dinner who may not vote on it (the club's setting is off).
create or replace function public.dinner_brigadier_excluded(p_event uuid, p_profile uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select not coalesce((select c.brigadiers_vote from public.club_events e join public.clubs c on c.id = e.club_id
                       where e.id = p_event), false)
         and public.is_dinner_brigadier(p_event, p_profile);
$$;

create or replace function public.dinner_eligible_count(p_event uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select count(*)::integer
  from public.club_event_answers a
  join public.club_events e on e.id = a.event_id
  where a.event_id = p_event and a.answer = 'attending'
    and public.is_club_member_profile(e.club_id, a.profile_id)
    and not public.dinner_brigadier_excluded(p_event, a.profile_id);
$$;

-- 'is_brigadier' here means "a brigadier who does not vote" (the vote screen's message).
create or replace function public.dinner_voting_state(p_event uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  ev record;
  me uuid := public.current_profile_id();
  attended boolean;
  brigadier boolean;
  voted boolean;
  result jsonb;
begin
  select e.id, e.club_id, e.event_date, e.voting_status, v.name as venue_name, c.rating_scale
    into ev
  from public.club_events e
  join public.clubs c on c.id = e.club_id
  left join public.venues v on v.id = e.venue_id
  where e.id = p_event;
  if ev.id is null or not public.is_member(ev.club_id) then
    raise exception 'This dinner is not in your club.' using errcode = '42501';
  end if;
  attended := exists (select 1 from public.club_event_answers a
                      where a.event_id = p_event and a.profile_id = me and a.answer = 'attending')
              and public.is_club_member_profile(ev.club_id, me);
  brigadier := public.dinner_brigadier_excluded(p_event, me);
  voted := exists (select 1 from public.dinner_voter_marks m where m.event_id = p_event and m.profile_id = me);
  result := jsonb_build_object(
    'event_id', ev.id,
    'event_date', ev.event_date,
    'venue_name', ev.venue_name,
    'status', ev.voting_status,
    'attended', attended,
    'is_brigadier', brigadier,
    'i_voted', voted,
    'i_can_vote', ev.voting_status = 'open' and attended and not brigadier and not voted,
    'scale', ev.rating_scale,
    'criteria', (select jsonb_agg(jsonb_build_object('code', d.code, 'label', d.label, 'builtin', d.ord < 0)
                                  order by d.ord, d.code)
                 from public.dinner_criteria(ev.club_id) d));
  if public.is_admin(ev.club_id) then
    result := result || jsonb_build_object(
      'voted_count', (select count(*)::integer from public.dinner_voter_marks m where m.event_id = p_event),
      'eligible_count', public.dinner_eligible_count(p_event));
  end if;
  return result;
end;
$$;

create or replace function public.voting_open_dinners(p_club integer)
returns table (event_id uuid, event_date date, venue_name text, i_voted boolean)
language sql
stable
security definer
set search_path = ''
as $$
  select e.id, e.event_date, v.name,
         exists (select 1 from public.dinner_voter_marks m where m.event_id = e.id and m.profile_id = me.id)
  from (select public.current_profile_id() as id) me
  join public.club_events e on e.club_id = p_club and e.voting_status = 'open'
  left join public.venues v on v.id = e.venue_id
  where public.is_member(p_club)
    and public.is_club_member_profile(p_club, me.id)
    and exists (select 1 from public.club_event_answers a
                where a.event_id = e.id and a.profile_id = me.id and a.answer = 'attending')
    and not public.dinner_brigadier_excluded(e.id, me.id)
  order by e.event_date desc;
$$;

create or replace function public.cast_dinner_vote(p_event uuid, p_scores jsonb)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  club integer;
  status text;
  me uuid := public.current_profile_id();
  new_code text;
  tries integer := 0;
begin
  -- one vote at a time per dinner (and the status cannot change under us)
  select e.club_id, e.voting_status into club, status
  from public.club_events e where e.id = p_event
  for update;
  if club is null or me is null or not public.is_member(club) then
    raise exception 'This dinner is not in your club.' using errcode = '42501';
  end if;
  if status <> 'open' then
    raise exception 'Voting is not open for this dinner.' using errcode = '22023';
  end if;
  if not public.is_club_member_profile(club, me)
     or not exists (select 1 from public.club_event_answers a
                    where a.event_id = p_event and a.profile_id = me and a.answer = 'attending') then
    raise exception 'Only members who attended this dinner can vote.' using errcode = '42501';
  end if;
  if public.dinner_brigadier_excluded(p_event, me) then
    raise exception 'Brigadiers do not vote on their own dinner.' using errcode = '42501';
  end if;
  perform public.dinner_check_scores(club, p_scores, true);

  -- the mark: a clash means already voted
  begin
    insert into public.dinner_voter_marks (event_id, profile_id) values (p_event, me);
  exception when unique_violation then
    raise exception 'You have already voted for this dinner.' using errcode = '23505';
  end;

  -- the ballot: a new vote number, then one row per criterion
  loop
    new_code := public.dinner_new_code();
    exit when not exists (select 1 from public.dinner_ballots b where b.event_id = p_event and b.code = new_code);
    tries := tries + 1;
    if tries > 20 then
      raise exception 'Could not make a vote number, please try again.' using errcode = '40001';
    end if;
  end loop;

  insert into public.dinner_ballots (event_id, code, category, score)
    select p_event, new_code, d.code, round((p_scores->>d.code)::numeric, 2)
    from public.dinner_criteria(club) d;

  return new_code;
end;
$$;

create or replace function public.admin_set_brigadiers_vote(p_club integer, p_on boolean)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if p_club is null or not public.is_admin(p_club) then
    raise exception 'Only admins of this club can change this setting.' using errcode = '42501';
  end if;
  update public.clubs set brigadiers_vote = coalesce(p_on, false) where id = p_club;
  return coalesce(p_on, false);
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Voting status: open, close, reopen. Never touches the ratings.
-- ---------------------------------------------------------------------------
create or replace function public.admin_set_voting(p_event uuid, p_open boolean)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  club integer;
  ev_date date;
  today date;
  status text;
  ballots integer;
begin
  select e.club_id, e.event_date, (now() at time zone c.timezone)::date, e.voting_status
    into club, ev_date, today, status
  from public.club_events e join public.clubs c on c.id = e.club_id
  where e.id = p_event
  for update of e;
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can open or close voting.' using errcode = '42501';
  end if;
  if coalesce(p_open, false) then
    if ev_date is null or ev_date > today then
      raise exception 'Voting can open from the day of the dinner.' using errcode = '22023';
    end if;
    update public.club_events set voting_status = 'open' where id = p_event;
    return 'open';
  end if;
  if status <> 'open' then
    raise exception 'Voting is not open for this dinner.' using errcode = '22023';
  end if;
  select count(distinct b.code)::integer into ballots from public.dinner_ballots b where b.event_id = p_event;
  update public.club_events set voting_status = 'closed', voters_count = ballots where id = p_event;
  return 'closed';
end;
$$;

-- Kept for a page opened before this step: closes voting only (p_overwrite is ignored).
create or replace function public.admin_close_voting(p_event uuid, p_overwrite boolean default false)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  perform public.admin_set_voting(p_event, false);
  return jsonb_build_object('ratings', public.dinner_ratings_json(p_event),
                            'voters_count', (select e.voters_count from public.club_events e where e.id = p_event),
                            'overall', public.dinner_overall(p_event));
end;
$$;

drop function if exists public.admin_recompute_from_ballots(uuid);

-- Averages of the current votes (members' and added ones). Any number of votes; nothing saved.
create or replace function public.admin_vote_averages(p_event uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  club integer := public.club_event_club(p_event);
begin
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can see its ratings.' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'ballot_count', (select count(distinct b.code)::integer from public.dinner_ballots b where b.event_id = p_event),
    'averages', public.dinner_ballot_averages(p_event));
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Ratings: every admin save logged, with whether it matched the votes
-- ---------------------------------------------------------------------------
create or replace function public.dinner_write_ratings(p_event uuid, p_ratings jsonb, p_source text, p_matched boolean)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  before_r jsonb := public.dinner_ratings_json(p_event);
  after_r jsonb;
  k text;
  v jsonb;
begin
  update public.club_events e set
    rating_food = case when p_ratings ? 'food' then (p_ratings->>'food')::numeric else e.rating_food end,
    rating_wine = case when p_ratings ? 'wine' then (p_ratings->>'wine')::numeric else e.rating_wine end,
    rating_vibe = case when p_ratings ? 'vibe' then (p_ratings->>'vibe')::numeric else e.rating_vibe end
  where e.id = p_event;
  for k, v in select * from jsonb_each(p_ratings) where key not in ('food', 'wine', 'vibe') loop
    if jsonb_typeof(v) = 'null' then
      delete from public.club_event_extra_ratings r where r.event_id = p_event and r.code = k;
    else
      insert into public.club_event_extra_ratings (event_id, code, value) values (p_event, k, (v #>> '{}')::numeric)
      on conflict (event_id, code) do update set value = excluded.value;
    end if;
  end loop;
  after_r := public.dinner_ratings_json(p_event);
  if p_source = 'manual' or after_r is distinct from before_r then
    insert into public.club_event_rating_log (event_id, changed_by, source, old, new, matched_votes)
    values (p_event, public.current_profile_id(), p_source, before_r, after_r, p_matched);
  end if;
  return after_r;
end;
$$;

create or replace function public.dinner_write_ratings(p_event uuid, p_ratings jsonb, p_source text)
returns jsonb
language sql
volatile
security definer
set search_path = ''
as $$
  select public.dinner_write_ratings(p_event, p_ratings, p_source, null::boolean);
$$;

create or replace function public.admin_save_ratings(p_event uuid, p_ratings jsonb)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  club integer;
  ev_date date;
  today date;
  avgs jsonb;
  wanted jsonb;
  matched boolean;
begin
  select e.club_id, e.event_date, (now() at time zone c.timezone)::date into club, ev_date, today
  from public.club_events e join public.clubs c on c.id = e.club_id
  where e.id = p_event
  for update of e;
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can change its ratings.' using errcode = '42501';
  end if;
  if ev_date is null or ev_date > today then
    raise exception 'Ratings can be given from the day of the dinner.' using errcode = '22023';
  end if;
  perform public.dinner_check_scores(club, p_ratings, false);
  -- do the figures after this save equal the averages of the votes (2 decimals)?
  avgs := public.dinner_ballot_averages(p_event);
  if avgs <> '{}'::jsonb then
    wanted := public.dinner_ratings_json(p_event) || p_ratings;
    matched := not exists (
      select 1 from public.dinner_criteria(club) d
      where round((wanted->>d.code)::numeric, 2) is distinct from round((avgs->>d.code)::numeric, 2));
  end if;
  return public.dinner_write_ratings(p_event, p_ratings, 'manual', matched);
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. Votes: list, add, delete
-- ---------------------------------------------------------------------------
drop function if exists public.admin_dinner_votes(uuid);
create function public.admin_dinner_votes(p_event uuid)
returns table (code text, scores jsonb, admin_added boolean)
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
  select b.code, jsonb_object_agg(b.category, b.score), bool_or(b.admin_added)
  from public.dinner_ballots b
  where b.event_id = p_event
  group by b.code
  order by bool_or(b.admin_added), length(b.code), b.code;
end;
$$;

create or replace function public.admin_add_ballot(p_event uuid, p_scores jsonb)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  club integer;
  ev_date date;
  today date;
  n integer;
  new_code text;
  clean jsonb;
begin
  select e.club_id, e.event_date, (now() at time zone c.timezone)::date, e.admin_votes_added + 1
    into club, ev_date, today, n
  from public.club_events e join public.clubs c on c.id = e.club_id
  where e.id = p_event
  for update of e;
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can add a vote.' using errcode = '42501';
  end if;
  if ev_date is null or ev_date > today then
    raise exception 'Votes can be added from the day of the dinner.' using errcode = '22023';
  end if;
  perform public.dinner_check_scores(club, p_scores, true);
  new_code := '-' || n;
  update public.club_events set admin_votes_added = n where id = p_event;
  insert into public.dinner_ballots (event_id, code, category, score, admin_added)
    select p_event, new_code, d.code, round((p_scores->>d.code)::numeric, 2), true
    from public.dinner_criteria(club) d;
  select jsonb_object_agg(b.category, b.score) into clean
  from public.dinner_ballots b where b.event_id = p_event and b.code = new_code;
  insert into public.dinner_ballot_log (event_id, action, code, admin_added, scores, changed_by)
  values (p_event, 'add', new_code, true, clean, public.current_profile_id());
  update public.club_events set voters_count = (select count(distinct b.code)::integer from public.dinner_ballots b where b.event_id = p_event)
  where id = p_event and voting_status = 'closed';
  return new_code;
end;
$$;

create or replace function public.admin_delete_ballot(p_event uuid, p_code text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  club integer;
  old_scores jsonb;
  was_added boolean;
begin
  select e.club_id into club from public.club_events e where e.id = p_event for update;
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can delete a vote.' using errcode = '42501';
  end if;
  select jsonb_object_agg(b.category, b.score), bool_or(b.admin_added) into old_scores, was_added
  from public.dinner_ballots b where b.event_id = p_event and b.code = p_code;
  if old_scores is null then
    raise exception 'There is no vote with this number.' using errcode = 'P0002';
  end if;
  delete from public.dinner_ballots b where b.event_id = p_event and b.code = p_code;
  insert into public.dinner_ballot_log (event_id, action, code, admin_added, scores, changed_by)
  values (p_event, 'delete', p_code, was_added, old_scores, public.current_profile_id());
  update public.club_events set voters_count = (select count(distinct b.code)::integer from public.dinner_ballots b where b.event_id = p_event)
  where id = p_event and voting_status = 'closed';
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Admin lists: emails, the brigadier setting
-- ---------------------------------------------------------------------------
drop function if exists public.admin_event_answers(uuid);
create function public.admin_event_answers(p_event uuid)
returns table (
  profile_id         uuid,
  display_name       text,
  is_member          boolean,
  answer             text,
  first_answered_at  timestamptz,
  last_changed_at    timestamptz,
  set_by             text,
  locked_by_admin    boolean,
  is_brigadier       boolean,
  has_voted          boolean,
  email              text
)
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
    raise exception 'Only admins of this club can see replies.' using errcode = '42501';
  end if;
  return query
  with people as (
    select p.id, p.display_name, p.email, true as is_current
    from public.club_profiles cp
    join public.profiles p on p.id = cp.profile_id
    where cp.club_id = club
      and exists (select 1 from public.club_access a where a.club_id = club and a.email = p.email)
    union
    select p.id, p.display_name, p.email, false
    from public.club_event_answers a
    join public.profiles p on p.id = a.profile_id
    where a.event_id = p_event and not public.is_club_member_profile(club, p.id)
  )
  select pe.id, pe.display_name, pe.is_current, a.answer, a.first_answered_at, a.last_changed_at, a.set_by, a.locked_by_admin,
         public.is_dinner_brigadier(p_event, pe.id),
         exists (select 1 from public.dinner_voter_marks m where m.event_id = p_event and m.profile_id = pe.id),
         pe.email::text
  from people pe
  left join public.club_event_answers a on a.event_id = p_event and a.profile_id = pe.id
  order by lower(pe.display_name);
end;
$$;

create or replace function public.admin_event_ratings(p_event uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  ev record;
  vals jsonb;
begin
  select e.id, e.club_id, e.event_date, e.voting_status, e.voters_count, e.brigadier_group_id, v.name as venue_name,
         c.rating_scale, c.overall_weights, c.brigadiers_vote, (now() at time zone c.timezone)::date as today
    into ev
  from public.club_events e
  join public.clubs c on c.id = e.club_id
  left join public.venues v on v.id = e.venue_id
  where e.id = p_event;
  if ev.id is null or not public.is_admin(ev.club_id) then
    raise exception 'Only admins of this club can see its ratings.' using errcode = '42501';
  end if;
  vals := public.dinner_ratings_json(p_event);
  return jsonb_build_object(
    'event_id', ev.id,
    'event_date', ev.event_date,
    'venue_name', ev.venue_name,
    'scale', ev.rating_scale,
    'weights', ev.overall_weights,
    'can_edit', ev.event_date is not null and ev.event_date <= ev.today,
    'criteria', (select jsonb_agg(jsonb_build_object('code', d.code, 'label', d.label, 'builtin', d.ord < 0,
                                                     'value', vals->d.code) order by d.ord, d.code)
                 from public.dinner_criteria(ev.club_id) d),
    'overall', public.dinner_overall(p_event),
    'voting_status', ev.voting_status,
    'voters_count', ev.voters_count,
    'voted_count', (select count(*)::integer from public.dinner_voter_marks m where m.event_id = p_event),
    'ballot_count', (select count(distinct b.code)::integer from public.dinner_ballots b where b.event_id = p_event),
    'eligible_count', public.dinner_eligible_count(p_event),
    'brigadiers_vote', ev.brigadiers_vote,
    'has_brigadiers', exists (select 1 from public.brigadier_group_members m where m.group_id = ev.brigadier_group_id));
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. Grants
-- ---------------------------------------------------------------------------
revoke execute on function public.dinner_brigadier_excluded(uuid, uuid)              from public, anon, authenticated;
revoke execute on function public.dinner_write_ratings(uuid, jsonb, text, boolean)   from public, anon, authenticated;
revoke execute on function public.dinner_write_ratings(uuid, jsonb, text)            from public, anon, authenticated;

revoke execute on function public.admin_set_brigadiers_vote(integer, boolean)        from public, anon;
revoke execute on function public.admin_dinner_votes(uuid)                           from public, anon;
revoke execute on function public.admin_add_ballot(uuid, jsonb)                      from public, anon;
revoke execute on function public.admin_delete_ballot(uuid, text)                    from public, anon;
revoke execute on function public.admin_event_answers(uuid)                          from public, anon;

grant execute on function public.admin_set_brigadiers_vote(integer, boolean)         to authenticated;
grant execute on function public.admin_dinner_votes(uuid)                            to authenticated;
grant execute on function public.admin_add_ballot(uuid, jsonb)                       to authenticated;
grant execute on function public.admin_delete_ballot(uuid, text)                     to authenticated;
grant execute on function public.admin_event_answers(uuid)                           to authenticated;

notify pgrst, 'reload schema';

commit;
