-- ===========================================================================
-- STEP 26: extra dinner ratings and each club's own Overall
-- ===========================================================================
--
-- Run once in the Supabase SQL Editor, after 025. Safe to run again. Nothing is deleted.
--
-- 1. clubs.overall_weights: the weight of each criterion in the club's Overall, e.g.
--    {"food": 2, "wine": 1, "vibe": 1}. Keys: food, wine, vibe and the club's extra criteria; each weight
--    a number >= 0, at least one > 0. The Nines keep 2/1/1 (today's formula); Dîner des Ronds become 1/1/1.
-- 2. club_extra_ratings: a club's extra criteria (code, label as the club writes it, position), e.g.
--    ('value', 'Value for money'). club_event_extra_ratings: one score per dinner and criterion, out of the
--    club's rating_scale like the three built-in ratings.
-- 3. dinner_overall(event): sum(weight x score) / sum(weights), rounded to 2 decimals, in the club's scale;
--    null unless every criterion with weight > 0 has a score. Weight 0 = shown on the card, not counted.
-- 4. club_dinner_map: the Overall from dinner_overall, plus extras = [{code, label, value}] by position.
--
-- Members cannot read or write the new tables directly: only through club_dinner_map (members of that club
-- only). Super admins change criteria, weights and scores in the SQL editor (or the import).

begin;

-- ---------------------------------------------------------------------------
-- 1. Extra criteria and their scores
-- ---------------------------------------------------------------------------
create table if not exists public.club_extra_ratings (
  club_id   integer not null references public.clubs (id) on delete cascade,
  code      text not null,
  label     text not null,
  position  integer not null default 0,
  primary key (club_id, code),
  constraint club_extra_ratings_code check (code ~ '^[a-z_]{1,30}$' and code not in ('food', 'wine', 'vibe')),
  constraint club_extra_ratings_label check (btrim(label) <> '' and char_length(label) <= 40)
);
alter table public.club_extra_ratings enable row level security;
revoke all on table public.club_extra_ratings from public, anon, authenticated;

create table if not exists public.club_event_extra_ratings (
  event_id  uuid not null references public.club_events (id) on delete cascade,
  code      text not null,
  value     numeric(5,2) not null,
  primary key (event_id, code),
  constraint club_event_extra_ratings_value check (value >= 0)
);
alter table public.club_event_extra_ratings enable row level security;
revoke all on table public.club_event_extra_ratings from public, anon, authenticated;

-- a score needs a criterion of the dinner's club, and fits the club's scale
create or replace function public.club_event_extra_ratings_check()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  club integer;
  scale smallint;
begin
  select e.club_id, c.rating_scale into club, scale
  from public.club_events e join public.clubs c on c.id = e.club_id
  where e.id = new.event_id;
  if not exists (select 1 from public.club_extra_ratings x where x.club_id = club and x.code = new.code) then
    raise exception 'Unknown rating "%" for this club.', new.code using errcode = '23514';
  end if;
  if new.value > scale then
    raise exception 'Ratings for this club are out of %.', scale using errcode = '23514';
  end if;
  return new;
end;
$$;
drop trigger if exists club_event_extra_ratings_check on public.club_event_extra_ratings;
create trigger club_event_extra_ratings_check
  before insert or update on public.club_event_extra_ratings
  for each row execute function public.club_event_extra_ratings_check();

-- ---------------------------------------------------------------------------
-- 2. Weights
-- ---------------------------------------------------------------------------
alter table public.clubs add column if not exists overall_weights jsonb not null default '{"food": 2, "wine": 1, "vibe": 1}';

-- keys: food, wine, vibe or one of the club's extra criteria; numbers >= 0; at least one > 0
create or replace function public.clubs_weights_check()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  k text;
  v jsonb;
  any_positive boolean := false;
begin
  if jsonb_typeof(new.overall_weights) <> 'object' then
    raise exception 'overall_weights must be an object such as {"food": 2, "wine": 1, "vibe": 1}.' using errcode = '23514';
  end if;
  for k, v in select * from jsonb_each(new.overall_weights) loop
    if k not in ('food', 'wine', 'vibe')
       and not exists (select 1 from public.club_extra_ratings x where x.club_id = new.id and x.code = k) then
      raise exception 'Unknown rating "%" in overall_weights: add it to club_extra_ratings first.', k using errcode = '23514';
    end if;
    if jsonb_typeof(v) <> 'number' or v::numeric < 0 then
      raise exception 'The weight of "%" must be a number of 0 or more.', k using errcode = '23514';
    end if;
    if v::numeric > 0 then any_positive := true; end if;
  end loop;
  if not any_positive then
    raise exception 'At least one weight in overall_weights must be more than 0.' using errcode = '23514';
  end if;
  return new;
end;
$$;
drop trigger if exists clubs_weights_check on public.clubs;
create trigger clubs_weights_check
  before insert or update of overall_weights on public.clubs
  for each row execute function public.clubs_weights_check();

-- a criterion still weighted in the Overall cannot be removed (set its weight to 0 or remove it first)
create or replace function public.club_extra_ratings_before_delete()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (select 1 from public.clubs c where c.id = old.club_id and c.overall_weights ? old.code) then
    raise exception 'Remove "%" from the club''s overall_weights first.', old.code using errcode = '23514';
  end if;
  return old;
end;
$$;
drop trigger if exists club_extra_ratings_before_delete on public.club_extra_ratings;
create trigger club_extra_ratings_before_delete
  before delete on public.club_extra_ratings
  for each row execute function public.club_extra_ratings_before_delete();

-- Les Ronds: 1/1/1 (decided by JB). Only while they still have the starting value, so a later choice stays.
update public.clubs set overall_weights = '{"food": 1, "wine": 1, "vibe": 1}'
where slug = 'lesronds' and overall_weights = '{"food": 2, "wine": 1, "vibe": 1}'::jsonb;

-- ---------------------------------------------------------------------------
-- 3. The Overall, in one place
-- ---------------------------------------------------------------------------
create or replace function public.dinner_overall(p_event uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  with e as (
    select ev.id, ev.rating_food, ev.rating_wine, ev.rating_vibe, c.overall_weights
    from public.club_events ev join public.clubs c on c.id = ev.club_id
    where ev.id = p_event
  ),
  w as (
    select x.key as code, x.value::numeric as weight
    from e cross join lateral jsonb_each_text(e.overall_weights) x
  ),
  s as (
    select 'food' as code, e.rating_food as value from e
    union all select 'wine', e.rating_wine from e
    union all select 'vibe', e.rating_vibe from e
    union all select r.code, r.value from public.club_event_extra_ratings r where r.event_id = p_event
  ),
  j as (
    select w.weight, s.value from w left join s on s.code = w.code where w.weight > 0
  )
  select case when count(*) = 0 or count(*) filter (where value is null) > 0 then null
              else round(sum(weight * value) / sum(weight), 2) end
  from j;
$$;

-- ---------------------------------------------------------------------------
-- 4. The club's dinners for the map: Overall from dinner_overall, and the extra scores
-- ---------------------------------------------------------------------------
drop function if exists public.club_dinner_map(integer);
create or replace function public.club_dinner_map(p_club integer)
returns table (
  event_id      uuid,
  venue_id      uuid,
  venue_name    text,
  address       text,
  lat           double precision,
  lng           double precision,
  event_date    date,
  season        text,
  month         text,
  brigadiers    jsonb,          -- display names: as stored on the dinner, else the brigadier group's members
  rating_food   numeric,        -- the dinner maps' "plate"
  rating_wine   numeric,        -- "bottles"
  rating_vibe   numeric,        -- "atmosphere"
  overall       numeric,        -- the club's weighted Overall (dinner_overall), null until every weighted score is in
  menu_url      text,           -- an https link, or a path in the private menus bucket
  rating_scale  smallint,       -- the club's scale: 10 for The Nines, 20 for Les Ronds
  source_ref    text,           -- the dinner's id from the old sheets, e.g. 'nines:#1.2' (null for new dinners)
  extras        jsonb           -- [{"code", "label", "value"}] the club's extra criteria, by position (value may be null)
)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  today date;
begin
  if not public.is_member(p_club) then
    return;   -- not a member of that club (club_access): nothing
  end if;
  select (now() at time zone c.timezone)::date into today from public.clubs c where c.id = p_club;
  return query
  select e.id, v.id, v.name, v.address, v.lat, v.lng, e.event_date, e.season, e.month,
         case when jsonb_array_length(e.brigadiers) > 0 or e.brigadier_group_id is null then e.brigadiers
              else coalesce((select jsonb_agg(p.display_name order by p.display_name)
                             from public.brigadier_group_members m join public.profiles p on p.id = m.profile_id
                             where m.group_id = e.brigadier_group_id), '[]'::jsonb) end,
         e.rating_food, e.rating_wine, e.rating_vibe,
         public.dinner_overall(e.id),
         e.menu_url, c.rating_scale, e.source_ref,
         coalesce((select jsonb_agg(jsonb_build_object('code', x.code, 'label', x.label, 'value', r.value)
                                    order by x.position, x.code)
                   from public.club_extra_ratings x
                   left join public.club_event_extra_ratings r on r.event_id = e.id and r.code = x.code
                   where x.club_id = e.club_id), '[]'::jsonb)
  from public.club_events e
  join public.venues v on v.id = e.venue_id
  join public.clubs c on c.id = e.club_id
  where e.club_id = p_club
    and not (e.event_date > today and e.rsvp_status = 'not_open')
  order by e.event_date desc, e.created_at desc;
end;
$$;

-- ---------------------------------------------------------------------------
-- Rights
-- ---------------------------------------------------------------------------
revoke execute on function public.club_event_extra_ratings_check()  from public, anon, authenticated;
revoke execute on function public.clubs_weights_check()             from public, anon, authenticated;
revoke execute on function public.club_extra_ratings_before_delete() from public, anon, authenticated;
revoke execute on function public.dinner_overall(uuid)              from public, anon, authenticated;
revoke execute on function public.club_dinner_map(integer)          from public, anon;
grant execute on function public.club_dinner_map(integer)           to authenticated;

notify pgrst, 'reload schema';

commit;
