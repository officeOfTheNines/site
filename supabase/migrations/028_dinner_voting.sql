-- ===========================================================================
-- STEP 28: admins edit dinner ratings; attendees vote anonymously
-- ===========================================================================
--
-- Run once in the Supabase SQL Editor, after 027. Safe to run again. Nothing is deleted.
--
-- A. Ratings on the site
--    admin_save_ratings(event, {"food": 8, "wine": null, ...}): admins of the dinner's club and super
--    admins; dinners dated today or earlier; each value 0..clubs.rating_scale with up to 2 decimals;
--    null clears a rating, a missing key leaves it as it is. Every change goes in club_event_rating_log
--    (old and new ratings), readable by that club's admins only.
--    admin_event_ratings(event): what the Ratings form needs (criteria, values, scale, weights, voting).
--
-- B. Anonymous voting by the attendees
--    club_events.voting_status: not_open -> open -> closed (final). voters_count: set when closed.
--    dinner_voter_marks (event_id, profile_id): "has voted". dinner_ballots (event_id, code, scores):
--    the votes, against a random vote number only. No timestamps, no serial ids, no grants: only the
--    functions below touch them, and nothing links a mark to a ballot.
--    Voters: members whose reply is 'attending', except members of the dinner's brigadier group.
--    Each vote rewrites all the dinner's ballots in random order, so the row order and the
--    transaction ids of the ballots do not tell which ballot came last.
--
--    dinner_voting_state(event)       members of the club (counts for admins only)
--    voting_open_dinners(club)        members: the club's dinners open for voting that they attended
--    cast_dinner_vote(event, scores)  returns the vote number, once
--    admin_set_voting(event, open)    open (or pause) voting; a closed dinner cannot be reopened
--    admin_close_voting(event, overwrite default false)
--                                     needs 3 ballots; writes the averages, voters_count, closes
--    admin_recompute_from_ballots(event)
--                                     closed dinners: averages again after a ballot was corrected in SQL
--    admin_event_answers(event)       now also is_brigadier and has_voted (admins only, as before)
--    admin_club_events(club)          now also voting_status, voters_count, has_ratings

begin;

-- ---------------------------------------------------------------------------
-- 1. Columns and tables
-- ---------------------------------------------------------------------------
alter table public.club_events add column if not exists voting_status text not null default 'not_open';
alter table public.club_events add column if not exists voters_count integer;
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'club_events_voting_status') then
    alter table public.club_events add constraint club_events_voting_status
      check (voting_status in ('not_open', 'open', 'closed'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'club_events_voters_count') then
    alter table public.club_events add constraint club_events_voters_count
      check (voters_count is null or voters_count >= 0);
  end if;
end;
$$;

create table if not exists public.club_event_rating_log (
  id          bigint generated always as identity primary key,
  event_id    uuid not null references public.club_events (id) on delete cascade,
  changed_by  uuid references public.profiles (id) on delete set null,
  changed_at  timestamptz not null default now(),
  source      text not null default 'manual',     -- manual | voting | recompute
  old         jsonb not null,
  new         jsonb not null,
  constraint club_event_rating_log_source check (source in ('manual', 'voting', 'recompute'))
);
create index if not exists club_event_rating_log_event_idx on public.club_event_rating_log (event_id, changed_at desc);
alter table public.club_event_rating_log enable row level security;
revoke all on table public.club_event_rating_log from public, anon, authenticated;
grant select on table public.club_event_rating_log to authenticated;
drop policy if exists club_event_rating_log_admins on public.club_event_rating_log;
create policy club_event_rating_log_admins on public.club_event_rating_log
  for select to authenticated
  using (public.is_admin(public.club_event_club(event_id)));

-- The votes. No member, no timestamp, no serial id.
create table if not exists public.dinner_ballots (
  event_id  uuid not null references public.club_events (id) on delete cascade,
  code      text not null,
  scores    jsonb not null,
  primary key (event_id, code),
  constraint dinner_ballots_code check (code ~ '^[A-HJKMNP-Z2-9]{4}-[A-HJKMNP-Z2-9]{4}$'),
  constraint dinner_ballots_scores check (jsonb_typeof(scores) = 'object')
);
alter table public.dinner_ballots enable row level security;
revoke all on table public.dinner_ballots from public, anon, authenticated;

-- "Has voted". No timestamp. Kept after voting closes (decided by JB).
create table if not exists public.dinner_voter_marks (
  event_id    uuid not null references public.club_events (id) on delete cascade,
  profile_id  uuid not null references public.profiles (id) on delete cascade,
  primary key (event_id, profile_id)
);
alter table public.dinner_voter_marks enable row level security;
revoke all on table public.dinner_voter_marks from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. Internal helpers (not callable from the site)
-- ---------------------------------------------------------------------------

-- The club's criteria in order: food, wine, vibe, then its extras by position.
create or replace function public.dinner_criteria(p_club integer)
returns table (code text, label text, ord integer)
language sql
stable
security definer
set search_path = ''
as $$
  select * from (values ('food', 'Plate', -3), ('wine', 'Bottles', -2), ('vibe', 'Atmosphere', -1)) b(code, label, ord)
  union all
  select x.code, x.label, x.position from public.club_extra_ratings x where x.club_id = p_club
  order by 3, 1;
$$;

-- The dinner's ratings as {"food": .., "wine": .., "vibe": .., <extra>: ..}; null where not rated.
create or replace function public.dinner_ratings_json(p_event uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('food', e.rating_food, 'wine', e.rating_wine, 'vibe', e.rating_vibe)
         || coalesce((select jsonb_object_agg(x.code, r.value)
                      from public.club_extra_ratings x
                      left join public.club_event_extra_ratings r on r.event_id = e.id and r.code = x.code
                      where x.club_id = e.club_id), '{}'::jsonb)
  from public.club_events e where e.id = p_event;
$$;

-- Writes ratings (keys present in p_ratings only; null clears) and logs the change. No checks of
-- who calls: the public functions check first.
create or replace function public.dinner_write_ratings(p_event uuid, p_ratings jsonb, p_source text)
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
  if after_r is distinct from before_r then
    insert into public.club_event_rating_log (event_id, changed_by, source, old, new)
    values (p_event, public.current_profile_id(), p_source, before_r, after_r);
  end if;
  return after_r;
end;
$$;

-- Checks a set of scores against the club's criteria and scale. p_all: every criterion required and
-- no nulls (a vote); otherwise any subset, null allowed (an admin edit).
create or replace function public.dinner_check_scores(p_club integer, p_scores jsonb, p_all boolean)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  scale smallint;
  k text;
  v jsonb;
  n numeric;
  c record;
begin
  if p_scores is null or jsonb_typeof(p_scores) <> 'object' then
    raise exception 'Scores must be an object such as {"food": 8}.' using errcode = '22023';
  end if;
  select cl.rating_scale into scale from public.clubs cl where cl.id = p_club;
  for k, v in select * from jsonb_each(p_scores) loop
    if not exists (select 1 from public.dinner_criteria(p_club) d where d.code = k) then
      raise exception 'Unknown rating "%" for this club.', k using errcode = '22023';
    end if;
    if jsonb_typeof(v) = 'null' then
      if p_all then
        raise exception 'Please give every score.' using errcode = '22023';
      end if;
      continue;
    end if;
    if jsonb_typeof(v) <> 'number' then
      raise exception 'Each score must be a number.' using errcode = '22023';
    end if;
    n := v::numeric;
    if n < 0 or n > scale then
      raise exception 'Scores are from 0 to %.', scale using errcode = '22023';
    end if;
    if n <> round(n, 2) then
      raise exception 'Scores can have up to two decimals.' using errcode = '22023';
    end if;
  end loop;
  if p_all then
    for c in select * from public.dinner_criteria(p_club) loop
      if not p_scores ? c.code then
        raise exception 'Please give every score.' using errcode = '22023';
      end if;
    end loop;
  end if;
end;
$$;

-- The dinner's brigadiers (its brigadier group's members).
create or replace function public.is_dinner_brigadier(p_event uuid, p_profile uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.club_events e
    join public.brigadier_group_members m on m.group_id = e.brigadier_group_id
    where e.id = p_event and m.profile_id = p_profile);
$$;

-- Eligible voters: current members whose reply is 'attending', minus the brigadiers.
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
    and not public.is_dinner_brigadier(p_event, a.profile_id);
$$;

-- Averages of the ballots per criterion, rounded to 2 decimals (criteria with no score in any ballot
-- are left out).
create or replace function public.dinner_ballot_averages(p_event uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(d.code, avg_v), '{}'::jsonb)
  from public.club_events e
  cross join lateral public.dinner_criteria(e.club_id) d
  cross join lateral (select round(avg((b.scores->>d.code)::numeric), 2) as avg_v
                      from public.dinner_ballots b
                      where b.event_id = e.id and b.scores ? d.code
                        and jsonb_typeof(b.scores->d.code) = 'number') a
  where e.id = p_event and a.avg_v is not null;
$$;

-- A random vote number, XXXX-XXXX, from 31 characters without 0/O, 1/I/L. The random bytes come from
-- gen_random_uuid() (cryptographically random, built in; bytes 0-5 and 10-11 have no fixed bits).
create or replace function public.dinner_new_code()
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  b bytea := uuid_send(gen_random_uuid());
  idx integer[] := array[0, 1, 2, 3, 4, 5, 10, 11];
  out text := '';
  i integer;
begin
  for i in 1..8 loop
    out := out || substr(alphabet, (get_byte(b, idx[i]) % 31) + 1, 1);
    if i = 4 then out := out || '-'; end if;
  end loop;
  return out;
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Part A: admins edit ratings
-- ---------------------------------------------------------------------------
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
  return public.dinner_write_ratings(p_event, p_ratings, 'manual');
end;
$$;

-- Everything the Ratings form needs.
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
  select e.id, e.club_id, e.event_date, e.voting_status, e.voters_count, v.name as venue_name,
         c.rating_scale, c.overall_weights, (now() at time zone c.timezone)::date as today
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
    'ballot_count', (select count(*)::integer from public.dinner_ballots b where b.event_id = p_event),
    'eligible_count', public.dinner_eligible_count(p_event));
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Part B: voting
-- ---------------------------------------------------------------------------

-- For members of the dinner's club. Counts for admins and super admins only.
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
  brigadier := public.is_dinner_brigadier(p_event, me);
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

-- The club's dinners open for voting that the member attended and is not a brigadier of.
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
    and not public.is_dinner_brigadier(e.id, me.id)
  order by e.event_date desc;
$$;

-- One vote. Returns the vote number only; the server cannot give it back later.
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
  ballot jsonb;
  new_code text;
  all_ballots jsonb;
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
  if public.is_dinner_brigadier(p_event, me) then
    raise exception 'Brigadiers do not vote on their own dinner.' using errcode = '42501';
  end if;
  perform public.dinner_check_scores(club, p_scores, true);

  -- the mark: a clash means already voted
  begin
    insert into public.dinner_voter_marks (event_id, profile_id) values (p_event, me);
  exception when unique_violation then
    raise exception 'You have already voted for this dinner.' using errcode = '23505';
  end;

  -- the ballot: numbers only, in the club's criteria
  select jsonb_object_agg(d.code, round((p_scores->>d.code)::numeric, 2))
    into ballot
  from public.dinner_criteria(club) d;
  loop
    new_code := public.dinner_new_code();
    exit when not exists (select 1 from public.dinner_ballots b where b.event_id = p_event and b.code = new_code);
    tries := tries + 1;
    if tries > 20 then
      raise exception 'Could not make a vote number, please try again.' using errcode = '40001';
    end if;
  end loop;

  -- rewrite every ballot of the dinner, in random order, with the new one among them: all ballots then
  -- share this transaction and the physical order says nothing about who voted last
  select coalesce(jsonb_agg(jsonb_build_object('code', b.code, 'scores', b.scores)), '[]'::jsonb)
         || jsonb_build_array(jsonb_build_object('code', new_code, 'scores', ballot))
    into all_ballots
  from public.dinner_ballots b where b.event_id = p_event;
  delete from public.dinner_ballots b where b.event_id = p_event;
  insert into public.dinner_ballots (event_id, code, scores)
    select p_event, x->>'code', x->'scores' from jsonb_array_elements(all_ballots) x order by random();

  return new_code;
end;
$$;

-- Open (p_open true) or pause (false) voting. Dinners dated today or earlier. Closed is final.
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
begin
  select e.club_id, e.event_date, (now() at time zone c.timezone)::date, e.voting_status
    into club, ev_date, today, status
  from public.club_events e join public.clubs c on c.id = e.club_id
  where e.id = p_event
  for update of e;
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can open or close voting.' using errcode = '42501';
  end if;
  if status = 'closed' then
    raise exception 'Voting for this dinner is closed and cannot be reopened.' using errcode = '22023';
  end if;
  if ev_date is null or ev_date > today then
    raise exception 'Voting can open from the day of the dinner.' using errcode = '22023';
  end if;
  update public.club_events set voting_status = case when coalesce(p_open, false) then 'open' else 'not_open' end
  where id = p_event;
  return case when coalesce(p_open, false) then 'open' else 'not_open' end;
end;
$$;

create or replace function public.admin_close_voting(p_event uuid, p_overwrite boolean default false)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  club integer;
  status text;
  ballots integer;
  has_ratings boolean;
  result jsonb;
begin
  select e.club_id, e.voting_status into club, status
  from public.club_events e where e.id = p_event
  for update;
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can open or close voting.' using errcode = '42501';
  end if;
  if status <> 'open' then
    raise exception 'Voting is not open for this dinner.' using errcode = '22023';
  end if;
  select count(*)::integer into ballots from public.dinner_ballots b where b.event_id = p_event;
  if ballots < 3 then
    raise exception 'At least 3 votes are needed to close voting (% so far).', ballots using errcode = '22023';
  end if;
  select exists (select 1 from jsonb_each(public.dinner_ratings_json(p_event)) j where jsonb_typeof(j.value) <> 'null')
    into has_ratings;
  if has_ratings and not coalesce(p_overwrite, false) then
    raise exception 'This dinner already has ratings. Confirm to replace them with the averages.' using errcode = 'P0001',
      hint = 'overwrite';
  end if;
  result := public.dinner_write_ratings(p_event, public.dinner_ballot_averages(p_event), 'voting');
  update public.club_events set voting_status = 'closed', voters_count = ballots where id = p_event;
  return jsonb_build_object('ratings', result, 'voters_count', ballots, 'overall', public.dinner_overall(p_event));
end;
$$;

create or replace function public.admin_recompute_from_ballots(p_event uuid)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  club integer;
  status text;
  ballots integer;
  result jsonb;
begin
  select e.club_id, e.voting_status into club, status
  from public.club_events e where e.id = p_event
  for update;
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can change its ratings.' using errcode = '42501';
  end if;
  if status <> 'closed' then
    raise exception 'Only a dinner whose voting is closed can be recomputed.' using errcode = '22023';
  end if;
  select count(*)::integer into ballots from public.dinner_ballots b where b.event_id = p_event;
  perform public.dinner_check_scores(club, b.scores, false) from public.dinner_ballots b where b.event_id = p_event;
  result := public.dinner_write_ratings(p_event, public.dinner_ballot_averages(p_event), 'recompute');
  update public.club_events set voters_count = ballots where id = p_event;
  return jsonb_build_object('ratings', result, 'voters_count', ballots, 'overall', public.dinner_overall(p_event));
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. Admin lists: Voted flags and voting state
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
  has_voted          boolean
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
    select p.id, p.display_name, true as is_current
    from public.club_profiles cp
    join public.profiles p on p.id = cp.profile_id
    where cp.club_id = club
      and exists (select 1 from public.club_access a where a.club_id = club and a.email = p.email)
    union
    select p.id, p.display_name, false
    from public.club_event_answers a
    join public.profiles p on p.id = a.profile_id
    where a.event_id = p_event and not public.is_club_member_profile(club, p.id)
  )
  select pe.id, pe.display_name, pe.is_current, a.answer, a.first_answered_at, a.last_changed_at, a.set_by, a.locked_by_admin,
         public.is_dinner_brigadier(p_event, pe.id),
         exists (select 1 from public.dinner_voter_marks m where m.event_id = p_event and m.profile_id = pe.id)
  from people pe
  left join public.club_event_answers a on a.event_id = p_event and a.profile_id = pe.id
  order by lower(pe.display_name);
end;
$$;

drop function if exists public.admin_club_events(integer);
create function public.admin_club_events(p_club integer)
returns table (
  event_id            uuid,
  event_date          date,
  venue_id            uuid,
  venue_name          text,
  brigadier_group_id  integer,
  brigadiers          jsonb,      -- names: the group's members, or the names stored on a past dinner
  rsvp_status         text,
  rsvp_deadline       timestamptz,
  attending           integer,
  not_attending       integer,
  voting_status       text,
  voters_count        integer,
  has_ratings         boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not public.is_admin(p_club) then
    raise exception 'Only admins of this club can see its dinners.' using errcode = '42501';
  end if;
  return query
  select e.id, e.event_date, e.venue_id, v.name, e.brigadier_group_id,
         case when e.brigadier_group_id is not null then
           coalesce((select jsonb_agg(p.display_name order by p.display_name)
                     from public.brigadier_group_members m join public.profiles p on p.id = m.profile_id
                     where m.group_id = e.brigadier_group_id), '[]'::jsonb)
         else e.brigadiers end,
         e.rsvp_status, e.rsvp_deadline,
         (select count(*)::integer from public.club_event_answers a where a.event_id = e.id and a.answer = 'attending'),
         (select count(*)::integer from public.club_event_answers a where a.event_id = e.id and a.answer = 'not_attending'),
         e.voting_status, e.voters_count,
         (e.rating_food is not null or e.rating_wine is not null or e.rating_vibe is not null
          or exists (select 1 from public.club_event_extra_ratings r where r.event_id = e.id))
  from public.club_events e
  left join public.venues v on v.id = e.venue_id
  where e.club_id = p_club
  order by e.event_date desc nulls last, e.created_at desc;
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Grants
-- ---------------------------------------------------------------------------
revoke execute on function public.dinner_criteria(integer)                       from public, anon, authenticated;
revoke execute on function public.dinner_ratings_json(uuid)                      from public, anon, authenticated;
revoke execute on function public.dinner_write_ratings(uuid, jsonb, text)        from public, anon, authenticated;
revoke execute on function public.dinner_check_scores(integer, jsonb, boolean)   from public, anon, authenticated;
revoke execute on function public.is_dinner_brigadier(uuid, uuid)                from public, anon, authenticated;
revoke execute on function public.dinner_eligible_count(uuid)                    from public, anon, authenticated;
revoke execute on function public.dinner_ballot_averages(uuid)                   from public, anon, authenticated;
revoke execute on function public.dinner_new_code()                              from public, anon, authenticated;

revoke execute on function public.admin_save_ratings(uuid, jsonb)                from public, anon;
revoke execute on function public.admin_event_ratings(uuid)                      from public, anon;
revoke execute on function public.dinner_voting_state(uuid)                      from public, anon;
revoke execute on function public.voting_open_dinners(integer)                   from public, anon;
revoke execute on function public.cast_dinner_vote(uuid, jsonb)                  from public, anon;
revoke execute on function public.admin_set_voting(uuid, boolean)                from public, anon;
revoke execute on function public.admin_close_voting(uuid, boolean)              from public, anon;
revoke execute on function public.admin_recompute_from_ballots(uuid)             from public, anon;
revoke execute on function public.admin_event_answers(uuid)                      from public, anon;
revoke execute on function public.admin_club_events(integer)                     from public, anon;

grant execute on function public.admin_save_ratings(uuid, jsonb)                 to authenticated;
grant execute on function public.admin_event_ratings(uuid)                       to authenticated;
grant execute on function public.dinner_voting_state(uuid)                       to authenticated;
grant execute on function public.voting_open_dinners(integer)                    to authenticated;
grant execute on function public.cast_dinner_vote(uuid, jsonb)                   to authenticated;
grant execute on function public.admin_set_voting(uuid, boolean)                 to authenticated;
grant execute on function public.admin_close_voting(uuid, boolean)               to authenticated;
grant execute on function public.admin_recompute_from_ballots(uuid)              to authenticated;
grant execute on function public.admin_event_answers(uuid)                       to authenticated;
grant execute on function public.admin_club_events(integer)                      to authenticated;

commit;
