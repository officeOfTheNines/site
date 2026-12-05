-- ===========================================================================
-- STEP 21: reco scoring, supports ("I have been too"), tags, Michelin distinction, closed restaurants
-- ===========================================================================
--
-- Run once in the Supabase SQL Editor, after 020. Safe to run again. Adds one settings table, one supports
-- table, columns on venues and reco_comments, and the scoring functions. Existing rows keep their values:
-- the one restaurant with Michelin stars today (2) becomes michelin_distinction '2_stars'.
--
-- Scoring (one global score per restaurant, the same for every viewer)
--   decay(t)   = 0.5 ^ ((age in days / 30.44) / half_life_months)                       half-life 3 months
--   counted    : every reco except "Only me"; each support on a counted reco; each past club dinner at
--                the restaurant that a member recommended afterwards (a counted reco dated on or after
--                the dinner) - so a dinner nobody recommended adds nothing
--   weights    : reco = decay(reco date); support = support_weight x decay(its reco's date, or its own
--                date when support_stamp = 'support'); dinner = dinner_weight x decay(dinner date)
--   raw        = the sum;  score = round(100 x (1 - exp(-raw / score_constant)))      4.4814 = -1/ln(0.8):
--                one fresh reco gives 20; the score nears 100 and never reaches it
--   club filter: restaurant_scores(club) counts only recos posted from that club, their supports, and
--                that club's dinners (a Nines member in Paris can pick Les Ronds' view)
-- Computed live on each call, so scores fade day by day and new recos count at once (about 140
-- restaurants today; a nightly materialised copy only pays off at thousands).
-- Every setting lives in one row of reco_settings, changed in the SQL Editor, no code change.

begin;

-- ---------------------------------------------------------------------------
-- Settings (one row)
-- ---------------------------------------------------------------------------
create table if not exists public.reco_settings (
  id                smallint primary key default 1 check (id = 1),
  half_life_months  numeric not null default 3      check (half_life_months > 0),
  score_constant    numeric not null default 4.4814 check (score_constant > 0),
  support_weight    numeric not null default 1.0    check (support_weight >= 0),
  support_stamp     text    not null default 'reco' check (support_stamp in ('reco', 'support')),
  dinner_weight     numeric not null default 1.0    check (dinner_weight >= 0),
  score_floor       numeric not null default 25     check (score_floor >= 0),   -- pins: points needed at base_zoom
  pin_spacing_px    integer not null default 38     check (pin_spacing_px > 0), -- pins: closer than this = skipped
  cell_px           integer not null default 150    check (cell_px > 0),        -- pins: best pin per cell always eligible
  base_zoom         numeric not null default 12     check (base_zoom between 1 and 20)   -- the city view
);
insert into public.reco_settings (id) values (1) on conflict (id) do nothing;
alter table public.reco_settings enable row level security;
drop policy if exists "members read the settings" on public.reco_settings;
create policy "members read the settings" on public.reco_settings
  for select to authenticated using ((select public.has_any_access()));
revoke all on table public.reco_settings from public, anon, authenticated;
grant select on table public.reco_settings to authenticated;

-- ---------------------------------------------------------------------------
-- Restaurants: Michelin distinction, Green Star, closed
-- ---------------------------------------------------------------------------
alter table public.venues add column if not exists michelin_distinction text not null default 'none';
alter table public.venues drop constraint if exists venues_michelin_distinction;
alter table public.venues add constraint venues_michelin_distinction
  check (michelin_distinction in ('none', 'plate', 'bib', '1_star', '2_stars', '3_stars'));
alter table public.venues add column if not exists green_star boolean not null default false;
alter table public.venues add column if not exists closed     boolean not null default false;
alter table public.venues add column if not exists closed_on  date;   -- when known; closed can be true without it

-- carry over michelin_stars (migration 020), then make it follow the distinction (the pages keep using it)
do $$
begin
  if exists (select 1 from information_schema.columns
             where table_schema = 'public' and table_name = 'venues' and column_name = 'michelin_stars'
               and is_generated = 'NEVER') then
    update public.venues
      set michelin_distinction = case michelin_stars when 1 then '1_star' when 2 then '2_stars' when 3 then '3_stars' end
      where michelin_stars between 1 and 3 and michelin_distinction = 'none';
    alter table public.venues drop constraint if exists venues_michelin_stars;
    alter table public.venues drop column michelin_stars;
    alter table public.venues add column michelin_stars smallint generated always as (
      case michelin_distinction when '1_star' then 1 when '2_stars' then 2 when '3_stars' then 3 end) stored;
  end if;
end $$;

grant select (michelin_stars, michelin_distinction, green_star, closed, closed_on) on table public.venues to authenticated;

-- ---------------------------------------------------------------------------
-- Tags on recos (lowercase words joined by hyphens, e.g. date-night)
-- ---------------------------------------------------------------------------
create or replace function public.tags_valid(p_tags text[])
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(cardinality(p_tags), 0) <= 12
     and not exists (select 1 from unnest(coalesce(p_tags, '{}'::text[])) t where t !~ '^[a-z0-9]+(-[a-z0-9]+)*$' or char_length(t) > 30);
$$;

alter table public.reco_comments add column if not exists tags text[] not null default '{}';
alter table public.reco_comments drop constraint if exists reco_comments_tags;
alter table public.reco_comments add constraint reco_comments_tags check (public.tags_valid(tags));
grant select (tags) on table public.reco_comments to authenticated;
grant update (tags) on table public.reco_comments to authenticated;

-- ---------------------------------------------------------------------------
-- Supports: "I have been too" on a reco
-- ---------------------------------------------------------------------------
create table if not exists public.reco_supports (
  id          uuid primary key default gen_random_uuid(),
  reco_id     uuid not null references public.reco_comments (id) on delete cascade,
  profile_id  uuid not null references public.profiles (id) on delete cascade,
  visited_on  date not null,
  note        text,
  photo_path  text,
  tags        text[] not null default '{}',
  created_at  timestamptz not null default now(),
  constraint reco_supports_once unique (reco_id, profile_id),
  constraint reco_supports_note check (char_length(coalesce(note, '')) <= 500),
  constraint reco_supports_tags check (public.tags_valid(tags)),
  constraint reco_supports_photo check (photo_path is null or photo_path ~ '^supports/[0-9a-f-]{36}\.jpg$')
);
create index if not exists reco_supports_reco_idx on public.reco_supports (reco_id);
create index if not exists reco_supports_profile_idx on public.reco_supports (profile_id);

-- tidy, and the rules a policy cannot say well: not on your own reco, not a future date
create or replace function public.reco_supports_before_write()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  new.note := nullif(btrim(new.note), '');
  new.tags := coalesce(array(select distinct lower(btrim(t)) from unnest(coalesce(new.tags, '{}'::text[])) t
                              where btrim(coalesce(t, '')) <> ''), '{}'::text[]);
  if tg_op = 'UPDATE' then
    new.id := old.id; new.reco_id := old.reco_id; new.profile_id := old.profile_id; new.created_at := old.created_at;
  else
    new.created_at := now();
  end if;
  if new.visited_on > (now() at time zone 'Europe/Paris')::date then   -- the later of the two clubs' "today"
    raise exception 'The visit date cannot be in the future.' using errcode = '22023';
  end if;
  if exists (select 1 from public.reco_comments c where c.id = new.reco_id and c.profile_id = new.profile_id) then
    raise exception 'You cannot support your own reco.' using errcode = '22023';
  end if;
  return new;
end;
$$;
drop trigger if exists reco_supports_before_write on public.reco_supports;
create trigger reco_supports_before_write before insert or update on public.reco_supports
  for each row execute function public.reco_supports_before_write();

-- Helpers for the rules below (members cannot read who wrote a reco, so the checks run here)
create or replace function public.can_see_reco(p_reco uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.reco_comments c
                 where c.id = p_reco and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id));
$$;
create or replace function public.can_support_reco(p_reco uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.reco_comments c
                 where c.id = p_reco and c.visibility <> 'me'
                   and c.profile_id is distinct from public.current_profile_id()
                   and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id));
$$;

-- a support is seen by whoever can see its reco (same club visibility as the recos)
alter table public.reco_supports enable row level security;
drop policy if exists "supports: seen with their reco" on public.reco_supports;
drop policy if exists "supports: add own"             on public.reco_supports;
drop policy if exists "supports: edit own"            on public.reco_supports;
drop policy if exists "supports: remove own"          on public.reco_supports;
create policy "supports: seen with their reco" on public.reco_supports
  for select to authenticated
  using (public.can_see_reco(reco_id));
create policy "supports: add own" on public.reco_supports
  for insert to authenticated
  with check (profile_id = (select public.current_profile_id()) and public.can_support_reco(reco_id));
create policy "supports: edit own" on public.reco_supports
  for update to authenticated
  using (profile_id = (select public.current_profile_id()))
  with check (profile_id = (select public.current_profile_id()));
create policy "supports: remove own" on public.reco_supports
  for delete to authenticated
  using (profile_id = (select public.current_profile_id()));
revoke all on table public.reco_supports from public, anon, authenticated;
grant select, delete on table public.reco_supports to authenticated;
grant insert (reco_id, profile_id, visited_on, note, photo_path, tags) on table public.reco_supports to authenticated;
grant update (visited_on, note, photo_path, tags) on table public.reco_supports to authenticated;

-- ---------------------------------------------------------------------------
-- Scores
-- ---------------------------------------------------------------------------
create or replace function public.reco_decay(p_at timestamptz, p_half_life numeric)
returns numeric
language sql
stable
set search_path = ''
as $$
  select power(0.5::numeric, greatest(extract(epoch from (now() - p_at)) / 86400.0, 0)::numeric / 30.44 / p_half_life);
$$;

-- One row per restaurant that has at least one counted reco. p_club null = every club; else that club only.
create or replace function public.restaurant_scores(p_club integer default null)
returns table (
  venue_id       uuid,
  raw            numeric,
  score          integer,
  reco_count     integer,
  support_count  integer,
  dinner_count   integer,
  last_activity  timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  with s as (select * from public.reco_settings where id = 1),
  recos as (
    select c.id, c.venue_id, c.created_at
    from public.reco_comments c
    where c.visibility <> 'me' and (p_club is null or c.club_id = p_club)
  ),
  sup as (
    select r.venue_id,
           (select support_weight from s) *
           public.reco_decay(case when (select support_stamp from s) = 'support' then x.created_at else r.created_at end,
                             (select half_life_months from s)) as w,
           x.created_at
    from public.reco_supports x join recos r on r.id = x.reco_id
  ),
  din as (
    select e.venue_id,
           (select dinner_weight from s) * public.reco_decay(e.event_date::timestamptz, (select half_life_months from s)) as w,
           e.event_date::timestamptz as at
    from public.club_events e
    join public.clubs cl on cl.id = e.club_id
    where e.venue_id is not null
      and e.event_date < (now() at time zone cl.timezone)::date
      and (p_club is null or e.club_id = p_club)
      and exists (select 1 from recos r where r.venue_id = e.venue_id and r.created_at::date >= e.event_date)
  ),
  parts as (
    select venue_id, public.reco_decay(created_at, (select half_life_months from s)) as w, 'reco' as kind, created_at as at from recos
    union all select venue_id, w, 'support', created_at from sup
    union all select venue_id, w, 'dinner', at from din
  )
  select p.venue_id,
         round(sum(p.w), 4),
         round(100 * (1 - exp(-sum(p.w) / (select score_constant from s))))::integer,
         count(*) filter (where p.kind = 'reco')::integer,
         count(*) filter (where p.kind = 'support')::integer,
         count(*) filter (where p.kind = 'dinner')::integer,
         max(p.at)
  from parts p
  where public.has_any_access()
  group by p.venue_id
  having count(*) filter (where p.kind = 'reco') > 0;
$$;

-- The spec's view: every club's scores (members only, through the function's check).
create or replace view public.restaurant_scores as
  select * from public.restaurant_scores(null);

-- The dinners that count for a restaurant ("The Nines dined here in May 2022"), same rule as the score.
create or replace function public.restaurant_counted_dinners(p_venue uuid, p_club integer default null)
returns table (club_id integer, club_name text, event_date date)
language sql
stable
security definer
set search_path = ''
as $$
  select e.club_id, cl.name, e.event_date
  from public.club_events e
  join public.clubs cl on cl.id = e.club_id
  where public.has_any_access()
    and e.venue_id = p_venue
    and e.event_date < (now() at time zone cl.timezone)::date
    and (p_club is null or e.club_id = p_club)
    and exists (select 1 from public.reco_comments c
                where c.venue_id = e.venue_id and c.visibility <> 'me' and c.created_at::date >= e.event_date
                  and (p_club is null or c.club_id = p_club))
  order by e.event_date desc;
$$;

-- ---------------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------------
revoke execute on function public.tags_valid(text[])                    from public, anon;
revoke execute on function public.reco_decay(timestamptz, numeric)      from public, anon;
revoke execute on function public.restaurant_scores(integer)            from public, anon;
revoke execute on function public.restaurant_counted_dinners(uuid, integer) from public, anon;
revoke execute on function public.reco_supports_before_write()          from public, anon, authenticated;
revoke execute on function public.can_see_reco(uuid)                    from public, anon;
revoke execute on function public.can_support_reco(uuid)                from public, anon;
grant execute on function public.can_see_reco(uuid)                     to authenticated;
grant execute on function public.can_support_reco(uuid)                 to authenticated;
grant execute on function public.tags_valid(text[])                     to authenticated;
grant execute on function public.reco_decay(timestamptz, numeric)       to authenticated;
grant execute on function public.restaurant_scores(integer)             to authenticated;
grant execute on function public.restaurant_counted_dinners(uuid, integer) to authenticated;
revoke all on table public.restaurant_scores from public, anon, authenticated;
grant select on table public.restaurant_scores to authenticated;

commit;

notify pgrst, 'reload schema';
