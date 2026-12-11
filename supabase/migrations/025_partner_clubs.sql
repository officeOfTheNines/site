-- ===========================================================================
-- STEP 25: partner clubs, four visibility levels, short names, per-viewer scores
-- ===========================================================================
--
-- Run once in the Supabase SQL Editor, after 024. Safe to run again. Nothing is deleted.
--
-- 1. club_partnerships: one row per partner pair (symmetric, not transitive). Only super admins write
--    it (SQL editor). Members never read the table; the helpers below answer for them.
-- 2. A reco is visible to: me (the author) | club (members of the club it is posted as) |
--    partners (that club and its partner clubs) | all (every club: label "All visible").
--    Every existing 'everyone' reco becomes 'partners', and The Nines <-> Dîner des Ronds become
--    partners in this same migration, so nobody sees anything new or loses anything.
-- 3. Defaults for a new reco: the person's own default (profiles.default_reco_visibility, any of the
--    four), else the posting club's (clubs.default_reco_visibility, never 'me'), else partners.
-- 4. profiles.short_name: saved once, unique ("James L.", then "James La." on a clash). A viewer who
--    shares a club with a person sees their full name on recos and supports; anyone else the short name.
-- 5. Scores per viewer: restaurant_scores counts only the recos the viewer may see (and their supports),
--    and only dinners of the viewer's clubs and partner clubs. Former and hidden members still count.
-- 6. Scopes ("Recos from"): visible (default) | my_clubs | partner_clubs | all, plus an optional club.
--
-- The site's current pages keep working until the new pages are published: 'everyone' sent by them is
-- read as 'partners', restaurant_scores still takes p_club alone, and the home feed's 'all_clubs' is read
-- as 'visible'.

begin;

-- ---------------------------------------------------------------------------
-- 1. Partnerships and the helpers
-- ---------------------------------------------------------------------------
create table if not exists public.club_partnerships (
  club_a      integer not null references public.clubs (id) on delete cascade,
  club_b      integer not null references public.clubs (id) on delete cascade,
  created_at  timestamptz not null default now(),
  created_by  text,
  primary key (club_a, club_b),
  constraint club_partnerships_order check (club_a < club_b)
);
alter table public.club_partnerships enable row level security;
revoke all on table public.club_partnerships from public, anon, authenticated;

-- A club the caller belongs to (a club_access row; unlike is_member, not every club for super admins)
create or replace function public.in_club(p_club integer)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.club_access a
                 where a.club_id = p_club and a.email = public.current_confirmed_email());
$$;

-- The clubs that partner with p_club
create or replace function public.partner_clubs(p_club integer)
returns setof integer
language sql
stable
security definer
set search_path = ''
as $$
  select case when cp.club_a = p_club then cp.club_b else cp.club_a end
  from public.club_partnerships cp
  where p_club in (cp.club_a, cp.club_b);
$$;

-- True when the caller belongs to a club that partners with p_club
create or replace function public.is_partner_member(p_club integer)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.partner_clubs(p_club) x where public.in_club(x));
$$;

-- A club whose partner-level recos and dinners the caller may see: their own clubs and their partners
create or replace function public.is_visible_club(p_club integer)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.has_any_access()
     and (public.is_super_admin() or public.in_club(p_club) or public.is_partner_member(p_club));
$$;

-- For the pages: my clubs and my partner clubs, with names ("Recos from", the members tree)
create or replace function public.my_visible_clubs()
returns table (club_id integer, slug text, name text, is_mine boolean)
language sql
stable
security definer
set search_path = ''
as $$
  select c.id, c.slug, c.name, public.in_club(c.id)
  from public.clubs c
  where public.has_any_access()
    and (public.in_club(c.id) or public.is_partner_member(c.id))
  order by public.in_club(c.id) desc, c.id;
$$;

-- ---------------------------------------------------------------------------
-- 2. Default visibility (club and person) and short names
-- ---------------------------------------------------------------------------
alter table public.clubs add column if not exists default_reco_visibility text not null default 'partners';
alter table public.clubs drop constraint if exists clubs_default_reco_visibility;
alter table public.clubs add constraint clubs_default_reco_visibility
  check (default_reco_visibility in ('club', 'partners', 'all'));

alter table public.profiles add column if not exists default_reco_visibility text;
alter table public.profiles drop constraint if exists profiles_default_reco_visibility;
alter table public.profiles add constraint profiles_default_reco_visibility
  check (default_reco_visibility is null or default_reco_visibility in ('me', 'club', 'partners', 'all'));
grant update (default_reco_visibility) on table public.profiles to authenticated;

alter table public.profiles add column if not exists short_name text;

-- "James Lambert" -> "James L."; taken -> "James La.", "James Lam." ...; then "James L. 2".
-- The family name is the first capitalised word after the first name (skips "de", "van").
create or replace function public.make_short_name(p_display_name text, p_profile uuid)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  parts text[] := regexp_split_to_array(btrim(coalesce(p_display_name, '')), '\s+');
  family text;
  base text;
  cand text;
  i integer;
  n integer;
begin
  if coalesce(array_length(parts, 1), 0) = 0 or parts[1] = '' then
    parts := array['Member'];
  end if;
  if array_length(parts, 1) > 1 then
    for i in 2 .. array_length(parts, 1) loop
      if left(parts[i], 1) <> lower(left(parts[i], 1)) then
        family := parts[i];
        exit;
      end if;
    end loop;
    family := coalesce(family, parts[array_length(parts, 1)]);
  end if;

  if family is null then
    base := parts[1];
    cand := base;
    if not exists (select 1 from public.profiles p
                   where lower(p.short_name) = lower(cand) and p.id is distinct from p_profile) then
      return cand;
    end if;
  else
    base := parts[1] || ' ' || upper(left(family, 1)) || '.';
    for n in 1 .. char_length(family) loop
      cand := parts[1] || ' ' || upper(left(family, 1)) || substr(family, 2, n - 1) || '.';
      continue when n > 1 and substr(family, n, 1) !~ '[[:alpha:]]';   -- skip "Dreux-." style cuts
      if not exists (select 1 from public.profiles p
                     where lower(p.short_name) = lower(cand) and p.id is distinct from p_profile) then
        return cand;
      end if;
    end loop;
  end if;
  n := 2;
  loop
    cand := base || ' ' || n;
    if not exists (select 1 from public.profiles p
                   where lower(p.short_name) = lower(cand) and p.id is distinct from p_profile) then
      return cand;
    end if;
    n := n + 1;
  end loop;
end;
$$;

-- Fill once, oldest profiles first (they keep the plainest name).
do $$
declare r record;
begin
  for r in select id, display_name from public.profiles where short_name is null order by created_on, id loop
    update public.profiles set short_name = public.make_short_name(r.display_name, r.id) where id = r.id;
  end loop;
end;
$$;

alter table public.profiles alter column short_name set not null;
alter table public.profiles drop constraint if exists profiles_short_name_shape;
alter table public.profiles add constraint profiles_short_name_shape
  check (btrim(short_name) <> '' and char_length(short_name) <= 60);
create unique index if not exists profiles_short_name_key on public.profiles (lower(short_name));

-- New profiles get one; a renamed person gets a new one unless a super admin chose it by hand
-- (an automatic one is what make_short_name gives for the old name). Members cannot set it themselves.
create or replace function public.profiles_short_name()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if new.short_name is null or btrim(new.short_name) = '' then
      new.short_name := public.make_short_name(new.display_name, new.id);
    end if;
  elsif new.display_name is distinct from old.display_name
        and new.short_name is not distinct from old.short_name
        and old.short_name = public.make_short_name(old.display_name, old.id) then
    new.short_name := public.make_short_name(new.display_name, new.id);
  end if;
  return new;
end;
$$;
drop trigger if exists profiles_short_name on public.profiles;
create trigger profiles_short_name
  before insert or update on public.profiles
  for each row execute function public.profiles_short_name();

-- The name a viewer may see for a person: full name when they share a club (has_full_view), else short.
create or replace function public.person_label(p_profile uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case when public.has_full_view(p.id) then p.display_name else p.short_name end
  from public.profiles p
  where p.id = p_profile;
$$;

-- The map's Members filter: the current listed members of one of my clubs or partner clubs who have a reco
-- (or a support on a reco) that I may see. Ids and short names only: no full names, photos or contacts.
create or replace function public.club_reco_people(p_club integer)
returns table (profile_id uuid, short_name text)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id, p.short_name
  from public.profiles p
  where public.is_visible_club(p_club)
    and public.is_current_member_profile_listed(p_club, p.id)
    and (exists (select 1 from public.reco_comments c
                 where c.profile_id = p.id and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id))
         or exists (select 1 from public.reco_supports s join public.reco_comments c on c.id = s.reco_id
                    where s.profile_id = p.id and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id)))
  order by lower(p.short_name);
$$;

-- ---------------------------------------------------------------------------
-- 3. Visibility: four values; existing 'everyone' becomes 'partners'; Nines <-> Ronds partners
-- ---------------------------------------------------------------------------
alter table public.reco_comments drop constraint if exists reco_comments_visibility;
alter table public.reco_comments disable trigger reco_comments_before_write;   -- keep updated_at as it is
update public.reco_comments set visibility = 'partners' where visibility = 'everyone';
alter table public.reco_comments enable trigger reco_comments_before_write;
alter table public.reco_comments alter column visibility set default 'partners';
alter table public.reco_comments add constraint reco_comments_visibility
  check (visibility in ('me', 'club', 'partners', 'all'));

insert into public.club_partnerships (club_a, club_b, created_by)
select least(a.id, b.id), greatest(a.id, b.id), 'migration 025'
from public.clubs a, public.clubs b
where a.slug = 'nines' and b.slug = 'lesronds'
on conflict do nothing;

-- The one rule
create or replace function public.can_see_reco_comment(p_visibility text, p_club integer, p_profile uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when not public.has_any_access() then false
    when public.is_super_admin() then true
    when p_profile is not null and p_profile = public.current_profile_id() then true
    when p_visibility = 'club' then public.is_member(p_club)
    when p_visibility = 'partners' then public.is_member(p_club) or public.is_partner_member(p_club)
    when p_visibility = 'all' then true
    else false
  end;
$$;

-- Tidy text; only body, visibility and tags change after posting. 'everyone' (from pages published
-- before this migration) is read as 'partners'.
create or replace function public.reco_comments_before_write()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  new.body := btrim(new.body);
  new.updated_at := now();
  if new.visibility = 'everyone' then
    new.visibility := 'partners';
  end if;
  if tg_op = 'INSERT' then
    new.created_at := now();
  else
    new.venue_id := old.venue_id;
    new.profile_id := old.profile_id;
    new.club_id := old.club_id;
    new.created_at := old.created_at;
  end if;
  return new;
end;
$$;

-- add_reco: visibility null = the person's default, else the posting club's
create or replace function public.add_reco(
  p_club integer,
  p_name text,
  p_address text,
  p_lat double precision,
  p_lng double precision,
  p_external_id text,
  p_body text,
  p_visibility text default null,
  p_venue_id uuid default null
)
returns table (venue_id uuid, comment_id uuid)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  me uuid := public.current_profile_id();
  ext text := nullif(btrim(p_external_id), '');
  vis text := nullif(btrim(p_visibility), '');
  pid uuid;
  cid uuid;
begin
  if me is null then
    raise exception 'You need a member profile to add a reco.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.club_access a
                 where a.club_id = p_club and a.email = public.current_confirmed_email()) then
    raise exception 'You can only post as a club you belong to.' using errcode = '42501';
  end if;
  if vis = 'everyone' then
    vis := 'partners';
  end if;
  vis := coalesce(vis,
                  (select pr.default_reco_visibility from public.profiles pr where pr.id = me),
                  (select cl.default_reco_visibility from public.clubs cl where cl.id = p_club),
                  'partners');
  if vis not in ('me', 'club', 'partners', 'all') then
    raise exception 'Visibility must be me, club, partners or all.' using errcode = '22023';
  end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then
    raise exception 'The location is missing or not valid.' using errcode = '22023';
  end if;

  -- serialise adds so two members adding the same place at once share one place
  perform pg_advisory_xact_lock(hashtext('public.venues.add'));

  if p_venue_id is not null and public.can_see_reco_place(p_venue_id) then
    pid := p_venue_id;
  end if;

  if pid is null then
    select p.id into pid
    from public.venues p
    where public.reco_place_matches(p, p_name, p_lat, p_lng, ext)
    order by (p.external_id is not distinct from ext) desc, public.reco_distance_m(p.lat, p.lng, p_lat, p_lng)
    limit 1;
  end if;

  if pid is null then
    insert into public.venues (name, address, lat, lng, external_id, created_by)
    values (btrim(p_name), nullif(btrim(p_address), ''), p_lat, p_lng, ext, me)
    returning id into pid;
  end if;

  insert into public.reco_comments (venue_id, profile_id, club_id, body, visibility)
  values (pid, me, p_club, btrim(p_body), vis)
  returning id into cid;

  return query select pid, cid;
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Scopes ("Recos from"): visible | my_clubs | partner_clubs | all, and optionally one club
-- ---------------------------------------------------------------------------
create or replace function public.reco_in_scope(p_scope text, p_club integer, p_reco_club integer, p_visibility text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select (p_club is null or p_reco_club = p_club)
     and case coalesce(p_scope, 'visible')
           when 'visible'       then true
           when 'my_clubs'      then public.in_club(p_reco_club)
           when 'partner_clubs' then not public.in_club(p_reco_club) and public.is_partner_member(p_reco_club)
           when 'all'           then p_visibility = 'all'
           else false
         end;
$$;

-- The venues with a visible reco in the scope (kept for older pages; the map filters in the page now)
create or replace function public.reco_scope_venue_ids(p_scope text default 'visible')
returns setof uuid
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  s text := case when p_scope = 'all_clubs' then 'visible' else p_scope end;
begin
  if s is null or s not in ('visible', 'my_clubs', 'partner_clubs', 'all') then
    raise exception 'Scope must be visible, my_clubs, partner_clubs or all.' using errcode = '22023';
  end if;
  return query
  select distinct c.venue_id
  from public.reco_comments c
  where public.has_any_access()
    and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id)
    and public.reco_in_scope(s, null, c.club_id, c.visibility);
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. Names on recos, supports, cards and follows
-- ---------------------------------------------------------------------------
create or replace function public.reco_comment_facts(p_comment uuid)
returns table (is_mine boolean, author_label text, shares_club boolean)
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(c.profile_id = public.current_profile_id(), false),
         public.person_label(pr.id),
         exists (select 1 from public.club_access a where a.email = pr.email and public.is_member(a.club_id))
  from public.reco_comments c
  join public.profiles pr on pr.id = c.profile_id
  where c.id = p_comment
    and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id);
$$;

create or replace function public.reco_feed()
returns table (
  venue_id      uuid,
  venue_name    text,
  address       text,
  lat           double precision,
  lng           double precision,
  comment_id    uuid,
  author_label  text,
  club_id       integer,
  club_name     text,
  body          text,
  visibility    text,
  created_at    timestamptz,
  updated_at    timestamptz,
  is_mine       boolean,
  can_delete    boolean,
  author_id     uuid,
  followed      boolean,
  michelin_stars smallint
)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id, p.name, p.address, p.lat, p.lng,
         c.id, public.person_label(c.profile_id), c.club_id, cl.name, c.body, c.visibility,
         c.created_at, c.updated_at,
         coalesce(c.profile_id = public.current_profile_id(), false),
         coalesce(c.profile_id = public.current_profile_id() or public.is_admin(c.club_id), false),
         case when c.profile_id is not null
                   and (public.is_visible_member(c.profile_id) or c.profile_id = public.current_profile_id())
              then c.profile_id end,
         coalesce(exists (select 1 from public.member_follows f
                          where f.follower_id = public.current_profile_id() and f.followed_id = c.profile_id), false),
         p.michelin_stars
  from public.venues p
  left join public.reco_comments c
    on c.venue_id = p.id and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id)
  left join public.clubs cl on cl.id = c.club_id
  where public.has_any_access()
    and public.can_see_reco_place(p.id)
  order by p.name, c.created_at desc nulls last;
$$;

create or replace function public.reco_supports_list(p_venue uuid)
returns table (
  id            uuid,
  reco_id       uuid,
  visited_on    date,
  visited_when  text,
  note          text,
  photo_path    text,
  tags          text[],
  created_at    timestamptz,
  author_label  text,
  author_id     uuid,
  is_mine       boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select s.id, s.reco_id, s.visited_on, s.visited_when, s.note, s.photo_path, s.tags, s.created_at,
         public.person_label(s.profile_id),
         case when public.is_visible_member(s.profile_id) or s.profile_id = public.current_profile_id()
              then s.profile_id end,
         coalesce(s.profile_id = public.current_profile_id(), false)
  from public.reco_supports s
  join public.reco_comments c on c.id = s.reco_id
  where public.has_any_access()
    and c.venue_id = p_venue
    and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id)
  order by s.visited_on desc nulls last, s.created_at desc;
$$;

create or replace function public.my_follows()
returns table (profile_id uuid, short_name text)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id, public.person_label(p.id)
  from public.member_follows f
  join public.profiles p on p.id = f.followed_id
  where f.follower_id = public.current_profile_id()
    and public.is_visible_member(p.id)
  order by lower(p.display_name);
$$;

-- member_card: the short name is the saved one
create or replace function public.member_card(p_profile uuid)
returns table (
  kind          text,
  profile_id    uuid,
  short_name    text,
  clubs         jsonb,
  full_club_id  integer,
  blur_path     text,
  following     boolean,
  is_me         boolean,
  reco_count    integer
)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := public.current_profile_id();
  full_view boolean;
  shared integer;
  posted jsonb;
begin
  if not public.has_any_access() or p_profile is null then
    return;
  end if;
  if not public.is_visible_member(p_profile) and p_profile is distinct from me then
    return;
  end if;
  full_view := public.has_full_view(p_profile);
  select cp.club_id into shared
  from public.club_profiles cp
  where cp.profile_id = p_profile and public.is_club_member_profile(cp.club_id, p_profile)
    and (public.is_member(cp.club_id) or public.is_super_admin())
  order by cp.listed desc, cp.club_id
  limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('club_id', x.club_id, 'name', x.name) order by x.club_id), '[]'::jsonb)
    into posted
  from (select distinct r.club_id, r.club_name as name from public.member_recos(p_profile) r) x;
  if posted = '[]'::jsonb then
    select coalesce(jsonb_agg(jsonb_build_object('club_id', cl.id, 'name', cl.name) order by cl.id), '[]'::jsonb)
      into posted
    from public.clubs cl
    where public.is_current_member_profile_listed(cl.id, p_profile);
  end if;
  return query
  select
    case when full_view then 'full' else 'simplified' end,
    p.id,
    p.short_name,
    posted,
    case when full_view then shared end,
    case when not full_view and p.photo_path is not null then p.id::text || '/blur.jpg' end,
    exists (select 1 from public.member_follows f where f.follower_id = me and f.followed_id = p.id),
    p.id = me,
    (select count(*)::integer from public.member_recos(p.id))
  from public.profiles p
  where p.id = p_profile;
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Home feed: scopes my_clubs | partner_clubs | all | visible | following ('all_clubs' = visible)
-- ---------------------------------------------------------------------------
create or replace function public.activity_feed(
  p_scope  text        default 'my_clubs',
  p_limit  integer     default 20,
  p_before timestamptz default null,
  p_club   integer     default null   -- the member's current club: "My clubs" = members of this club
)
returns table (
  event_type   text,
  created_at   timestamptz,
  comment_id   uuid,
  venue_id     uuid,
  venue_name   text,
  area         text,
  author_label text,
  club_name    text,
  stars        smallint,
  price_level  smallint,
  snippet      text,
  image_path   text,
  author_id    uuid,
  followed     boolean
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  s text := case when p_scope = 'all_clubs' then 'visible' else p_scope end;
begin
  if s is null or s not in ('my_clubs', 'partner_clubs', 'all', 'visible', 'following') then
    raise exception 'Scope must be my_clubs, partner_clubs, all, visible or following.' using errcode = '22023';
  end if;
  if p_club is not null and not public.is_member(p_club) then
    return;
  end if;
  return query
  select
    case when exists (
      select 1 from public.reco_comments e
      where e.venue_id = c.venue_id and (e.created_at, e.id) < (c.created_at, c.id)
    ) then 'comment_added' else 'reco_added' end,
    c.created_at,
    c.id,
    p.id,
    p.name,
    public.reco_area(p.address),
    f.author_label,
    cl.name,
    p.michelin_stars,
    null::smallint,
    case when char_length(c.body) > 140 then rtrim(left(c.body, 139)) || '…' else c.body end,
    null::text,
    a.author_id,
    coalesce(a.followed, false)
  from public.reco_comments c
  cross join lateral public.reco_comment_facts(c.id) f      -- no row unless the viewer may see the reco
  left join lateral public.reco_comment_author_view(c.id) a on true
  join public.venues p on p.id = c.venue_id
  left join public.clubs cl on cl.id = c.club_id
  where public.has_any_access()
    and (p_before is null or c.created_at < p_before)
    and not f.is_mine
    and c.visibility <> 'me'
    and case s
          when 'following' then coalesce(a.followed, false) and a.author_id is not null
          when 'my_clubs'  then case when p_club is null then f.shares_club
                                     else public.reco_comment_author_in_club(c.id, p_club) end
          else public.reco_in_scope(s, null, c.club_id, c.visibility)
        end
  order by c.created_at desc, c.id desc
  limit least(greatest(coalesce(p_limit, 20), 1), 50);
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. Scores, per viewer
-- ---------------------------------------------------------------------------
-- Counted: the recos the viewer may see (never 'me'), in the scope; the supports on them; the past
-- dinners of the viewer's clubs and partner clubs (in the scope) at a restaurant with a counted reco
-- dated on or after the dinner. Former and hidden members' recos and supports count.
drop view if exists public.restaurant_scores;
drop function if exists public.restaurant_scores(integer);
create or replace function public.restaurant_scores(p_club integer default null, p_scope text default 'visible')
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
    where c.visibility <> 'me'
      and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id)
      and public.reco_in_scope(p_scope, p_club, c.club_id, c.visibility)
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
      and public.is_visible_club(e.club_id)
      and public.reco_in_scope(case when p_scope = 'all' then 'visible' else p_scope end, p_club, e.club_id, 'all')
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

-- every score the viewer may see, in their widest scope
create or replace view public.restaurant_scores as
  select * from public.restaurant_scores(null, 'visible');

-- The dinners that count for one restaurant, same rule as the score
drop function if exists public.restaurant_counted_dinners(uuid, integer);
create or replace function public.restaurant_counted_dinners(p_venue uuid, p_club integer default null, p_scope text default 'visible')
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
    and public.is_visible_club(e.club_id)
    and public.reco_in_scope(case when p_scope = 'all' then 'visible' else p_scope end, p_club, e.club_id, 'all')
    and exists (select 1 from public.reco_comments c
                where c.venue_id = e.venue_id and c.visibility <> 'me' and c.created_at::date >= e.event_date
                  and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id)
                  and public.reco_in_scope(p_scope, p_club, c.club_id, c.visibility))
  order by e.event_date desc;
$$;

-- Which clubs dined at a restaurant (gold / bronze pins): only the viewer's clubs and partner clubs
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
    and public.is_visible_club(e.club_id)
    and public.can_see_reco_place(e.venue_id)
  group by 1, 2, 3, 4
  order by 4 desc;
$$;

-- ---------------------------------------------------------------------------
-- Rights
-- ---------------------------------------------------------------------------
revoke execute on function public.in_club(integer)                 from public, anon;
revoke execute on function public.partner_clubs(integer)           from public, anon, authenticated;
revoke execute on function public.is_partner_member(integer)       from public, anon;
revoke execute on function public.is_visible_club(integer)         from public, anon;
revoke execute on function public.my_visible_clubs()               from public, anon;
revoke execute on function public.make_short_name(text, uuid)      from public, anon, authenticated;
revoke execute on function public.profiles_short_name()            from public, anon, authenticated;
revoke execute on function public.person_label(uuid)               from public, anon, authenticated;
revoke execute on function public.reco_in_scope(text, integer, integer, text) from public, anon;
revoke execute on function public.club_reco_people(integer)       from public, anon;
revoke execute on function public.restaurant_scores(integer, text) from public, anon;
revoke execute on function public.restaurant_counted_dinners(uuid, integer, text) from public, anon;
grant execute on function public.in_club(integer)                  to authenticated;
grant execute on function public.is_partner_member(integer)        to authenticated;
grant execute on function public.is_visible_club(integer)          to authenticated;
grant execute on function public.my_visible_clubs()                to authenticated;
grant execute on function public.reco_in_scope(text, integer, integer, text) to authenticated;
grant execute on function public.club_reco_people(integer)        to authenticated;
grant execute on function public.restaurant_scores(integer, text)  to authenticated;
grant execute on function public.restaurant_counted_dinners(uuid, integer, text) to authenticated;
revoke all on table public.restaurant_scores from public, anon;
grant select on table public.restaurant_scores to authenticated;

notify pgrst, 'reload schema';

commit;
