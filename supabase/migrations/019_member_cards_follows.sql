-- ===========================================================================
-- STEP 19: member reco counts and lists, two kinds of member card, follows
-- ===========================================================================
--
-- Run once in the Supabase SQL Editor, after 018. Safe to run again. Adds one table (member_follows),
-- adds functions, replaces reco_feed / activity_feed (two new columns, one new scope), hides former
-- members from the directory and tightens who may open members' photos. No existing row is changed or deleted.
--
-- Words used below
--   current member of club C : a card in C (club_profiles) AND that email on C's access list
--   visible member           : a current member whose card is listed in at least one club; hidden
--                              (listed = false) and former members are never shown, counted,
--                              clickable or followable
--   shares a club            : the viewer is a member of a club where the person is a current member
--   full view                : the viewer shares a club with the person, is the person, is a super
--                              admin, or is an admin of a club where the person has a card
--
-- Recos follow the existing rule (can_see_reco_comment): 'everyone' = any signed-in member of any club,
-- 'club' = members of the club it was posted from, 'me' = the author. Following grants nothing more.
--
-- Photos: today any signed-in member may open any file in the private headshots bucket (and the
-- paths are guessable: <profile id>/avatar.jpg). From now on:
--   <profile id>/avatar.jpg, club-<n>.jpg : only people with the full view of that person
--   <profile id>/blur.jpg                 : any signed-in member (a 24 px, blurred copy made by the
--                                           page when the photo is uploaded; never the original)

begin;

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------
create or replace function public.is_current_member_profile_listed(p_club integer, p_profile uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.club_profiles cp
    join public.profiles p on p.id = cp.profile_id
    where cp.club_id = p_club and cp.profile_id = p_profile and cp.listed
      and exists (select 1 from public.club_access a where a.club_id = p_club and a.email = p.email)
  );
$$;

-- A visible member: current and listed in at least one club.
create or replace function public.is_visible_member(p_profile uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.club_profiles cp
                 where cp.profile_id = p_profile
                   and public.is_current_member_profile_listed(cp.club_id, p_profile));
$$;

-- The full view of a person (see the header). Never true for someone without any access.
create or replace function public.has_full_view(p_profile uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.has_any_access() and (
       p_profile = public.current_profile_id()
    or public.is_super_admin()
    or exists (select 1 from public.club_profiles cp
               where cp.profile_id = p_profile and public.is_admin(cp.club_id))
    or exists (select 1 from public.club_profiles cp
               where cp.profile_id = p_profile
                 and public.is_member(cp.club_id)
                 and public.is_club_member_profile(cp.club_id, p_profile))
  );
$$;

-- Photo paths: avatar, club photo, and now the blurred copy.
create or replace function public.profile_id_from_path(p_path text)
returns uuid
language sql
immutable
set search_path = ''
as $$
  select case
    when p_path ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/(avatar|blur|club-[0-9]{1,9})\.jpg$'
      then split_part(p_path, '/', 1)::uuid
  end;
$$;

-- ---------------------------------------------------------------------------
-- Follows
-- ---------------------------------------------------------------------------
create table if not exists public.member_follows (
  follower_id  uuid not null references public.profiles (id) on delete cascade,
  followed_id  uuid not null references public.profiles (id) on delete cascade,
  created_at   timestamptz not null default now(),
  primary key (follower_id, followed_id),
  constraint member_follows_not_self check (follower_id <> followed_id)
);
create index if not exists member_follows_followed_idx on public.member_follows (followed_id);

alter table public.member_follows enable row level security;
drop policy if exists "follows: read own"   on public.member_follows;
drop policy if exists "follows: add own"    on public.member_follows;
drop policy if exists "follows: remove own" on public.member_follows;
create policy "follows: read own" on public.member_follows
  for select to authenticated
  using (follower_id = (select public.current_profile_id()));
create policy "follows: add own" on public.member_follows
  for insert to authenticated
  with check (follower_id = (select public.current_profile_id())
              and public.is_visible_member(followed_id)
              and (select public.has_any_access()));
create policy "follows: remove own" on public.member_follows
  for delete to authenticated
  using (follower_id = (select public.current_profile_id()));
revoke all on table public.member_follows from public, anon, authenticated;
grant select, insert, delete on table public.member_follows to authenticated;

-- The people I follow who are still visible (hidden and former members drop out of the list; their
-- rows stay, so they come back if they are shown again).
create or replace function public.my_follows()
returns table (profile_id uuid, short_name text)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id, public.reco_author_label(p.display_name)
  from public.member_follows f
  join public.profiles p on p.id = f.followed_id
  where f.follower_id = public.current_profile_id()
    and public.is_visible_member(p.id)
  order by lower(p.display_name);
$$;

-- ---------------------------------------------------------------------------
-- A member's recos, as the viewer may see them; the count is the same query counted
-- ---------------------------------------------------------------------------
create or replace function public.member_recos(p_profile uuid)
returns table (
  comment_id  uuid,
  venue_id    uuid,
  venue_name  text,
  area        text,
  lat         double precision,
  lng         double precision,
  body        text,
  club_id     integer,
  club_name   text,
  created_at  timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select c.id, v.id, v.name, public.reco_area(v.address), v.lat, v.lng, c.body, c.club_id, cl.name, c.created_at
  from public.reco_comments c
  join public.venues v on v.id = c.venue_id
  join public.clubs cl on cl.id = c.club_id
  where c.profile_id = p_profile
    and (public.is_visible_member(p_profile) or p_profile = public.current_profile_id())
    and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id)
  order by c.created_at desc, c.id desc;
$$;

-- Counts for many people at once (directory, feed, map); nothing for hidden or former members.
create or replace function public.member_reco_counts(p_profiles uuid[])
returns table (profile_id uuid, reco_count integer)
language sql
stable
security definer
set search_path = ''
as $$
  select x, (select count(*)::integer from public.member_recos(x))
  from (select distinct unnest(coalesce(p_profiles, '{}'::uuid[])) as x limit 500) ids
  where public.is_visible_member(x) or x = public.current_profile_id();
$$;

-- ---------------------------------------------------------------------------
-- The member card, decided per viewer
-- ---------------------------------------------------------------------------
-- kind 'full'       : full_club_id = a club the viewer can open the person's full card in (the page
--                     shows that club's directory card); nothing personal is returned here.
-- kind 'simplified' : ONLY short name, the clubs they post from, the blurred photo's path, follow
--                     state and the reco count. No full name, email, phone, bio, role, dinners.
-- Nothing at all (no row) for hidden or former members, or for a viewer without access.
create or replace function public.member_card(p_profile uuid)
returns table (
  kind          text,
  profile_id    uuid,
  short_name    text,
  clubs         jsonb,          -- [{"club_id": 1, "name": "The Nines"}]: the clubs their visible recos come from, else their clubs
  full_club_id  integer,
  blur_path     text,           -- simplified only: '<profile id>/blur.jpg' when they have a photo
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
    public.reco_author_label(p.display_name),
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
-- Feeds: who wrote it (clickable only for visible members) and "Following"
-- ---------------------------------------------------------------------------
drop function if exists public.reco_feed();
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
  author_id     uuid,         -- null unless the author is a visible member (or the viewer)
  followed      boolean       -- the viewer follows the author
)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id, p.name, p.address, p.lat, p.lng,
         c.id, public.reco_author_label(pr.display_name), c.club_id, cl.name, c.body, c.visibility,
         c.created_at, c.updated_at,
         coalesce(c.profile_id = public.current_profile_id(), false),
         coalesce(c.profile_id = public.current_profile_id() or public.is_admin(c.club_id), false),
         case when c.profile_id is not null
                   and (public.is_visible_member(c.profile_id) or c.profile_id = public.current_profile_id())
              then c.profile_id end,
         coalesce(exists (select 1 from public.member_follows f
                          where f.follower_id = public.current_profile_id() and f.followed_id = c.profile_id), false)
  from public.venues p
  left join public.reco_comments c
    on c.venue_id = p.id and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id)
  left join public.profiles pr on pr.id = c.profile_id
  left join public.clubs cl on cl.id = c.club_id
  where public.has_any_access()
    and public.can_see_reco_place(p.id)
  order by p.name, c.created_at desc nulls last;
$$;

-- For a reco the caller can see: its author's id when the author is a visible member (else null), and
-- whether the caller follows them. (The feed runs with the caller's rights, and members cannot read
-- reco_comments.profile_id directly.)
create or replace function public.reco_comment_author_view(p_comment uuid)
returns table (author_id uuid, followed boolean)
language sql
stable
security definer
set search_path = ''
as $$
  select case when public.is_visible_member(c.profile_id) then c.profile_id end,
         exists (select 1 from public.member_follows f
                 where f.follower_id = public.current_profile_id() and f.followed_id = c.profile_id)
  from public.reco_comments c
  where c.id = p_comment
    and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id);
$$;

drop function if exists public.activity_feed(text, integer, timestamptz, integer);
create or replace function public.activity_feed(
  p_scope  text        default 'my_clubs',   -- 'my_clubs', 'all_clubs' or 'following'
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
  author_id    uuid,          -- null unless the author is a visible member
  followed     boolean        -- the viewer follows the author ("Following" tag)
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  if p_scope is null or p_scope not in ('my_clubs', 'all_clubs', 'following') then
    raise exception 'Scope must be my_clubs, all_clubs or following.' using errcode = '22023';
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
    null::smallint,
    null::smallint,
    case when char_length(c.body) > 140 then rtrim(left(c.body, 139)) || '…' else c.body end,
    null::text,
    a.author_id,
    coalesce(a.followed, false)
  from public.reco_comments c
  cross join lateral public.reco_comment_facts(c.id) f
  left join lateral public.reco_comment_author_view(c.id) a on true
  join public.venues p on p.id = c.venue_id
  left join public.clubs cl on cl.id = c.club_id
  where public.has_any_access()
    and (p_before is null or c.created_at < p_before)
    and not f.is_mine
    and c.visibility <> 'me'
    and (c.visibility <> 'club' or public.is_member(c.club_id))
    and case
          when p_scope = 'following' then coalesce(a.followed, false) and a.author_id is not null
          else
            (case when p_club is null then f.shares_club else public.reco_comment_author_in_club(c.id, p_club) end
             or (p_scope = 'all_clubs' and c.visibility = 'everyone'))
        end
  order by c.created_at desc, c.id desc
  limit least(greatest(coalesce(p_limit, 20), 1), 50);
end;
$$;

-- ---------------------------------------------------------------------------
-- Photos: originals only with the full view; the blurred copy for any member
-- ---------------------------------------------------------------------------
drop policy if exists "headshots: club members view" on storage.objects;
drop policy if exists "headshots: full view, or the blurred copy" on storage.objects;
create policy "headshots: full view, or the blurred copy" on storage.objects
  for select to authenticated
  using (
    bucket_id = 'headshots'
    and (select public.has_any_access())
    and public.profile_id_from_path(name) is not null
    and (name like '%/blur.jpg' or public.has_full_view(public.profile_id_from_path(name)))
  );
-- (upload / replace / delete stay as they are: own photos, or a club admin for their members; the
--  blurred copy follows the same rule because profile_id_from_path now accepts it)

-- ---------------------------------------------------------------------------
-- Directory: former members (a card but no access any more) are hidden, like hidden cards.
-- Same columns as before (former_member is now always false); relations skip them too.
-- ---------------------------------------------------------------------------
create or replace function public.member_relations(p_club integer, p_profile_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'profile_id', other.id,
           'display_name', other.display_name,
           'relation', case when theirs.is_godson = 1 and mine.is_godson = 0 then 'godson'
                            when theirs.is_godson = 0 and mine.is_godson = 1 then 'godfather'
                            else 'co_brigadier' end,
           'group_id', g.id)
         order by g.id, other.display_name), '[]'::jsonb)
  from public.brigadier_groups g
  join public.brigadier_group_members mine on mine.group_id = g.id and mine.profile_id = p_profile_id
  join public.brigadier_group_members theirs on theirs.group_id = g.id and theirs.profile_id <> p_profile_id
  join public.profiles other on other.id = theirs.profile_id
  join public.club_profiles ocp on ocp.profile_id = other.id and ocp.club_id = p_club
  where g.club_id = p_club
    and ocp.listed
    and exists (select 1 from public.club_access a where a.club_id = p_club and a.email = other.email);
$$;

create or replace function public.directory(p_club integer)
returns table (
  profile_id     uuid,
  display_name   text,
  bio            text,
  photo_path     text,
  email          text,
  phone          text,
  former_member  boolean,
  foreign_member boolean,
  co_brigadiers  text[],
  member_number  integer,
  club_role      text,
  occupation     text,
  other_clubs    text[],
  address        text,
  private_fields text[],     -- admins only: of 'email', 'phone', 'address', those other members cannot see
  relations      jsonb       -- [{ profile_id, display_name, relation: godson | godfather | co_brigadier, group_id }]
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    p.id,
    p.display_name,
    cp.bio,
    coalesce(cp.override_photo_path, p.photo_path),
    case when cp.show_email or public.is_admin(p_club) then p.email end,
    case when cp.show_phone or public.is_admin(p_club) then p.phone end,
    not exists (select 1 from public.club_access a where a.club_id = p_club and a.email = p.email),
    cp.foreign_member,
    public.co_brigadier_names(p_club, p.id),
    cp.member_number,
    cp.club_role,
    cp.occupation,
    cp.other_clubs,
    case when cp.show_address or public.is_admin(p_club) then cp.address end,
    case when public.is_admin(p_club) then
      array_remove(array[case when not cp.show_email then 'email' end,
                         case when not cp.show_phone then 'phone' end,
                         case when not cp.show_address then 'address' end], null)
    end,
    public.member_relations(p_club, p.id)
  from public.club_profiles cp
  join public.profiles p on p.id = cp.profile_id
  where public.is_member(p_club)
    and cp.club_id = p_club
    and cp.listed
    and exists (select 1 from public.club_access a where a.club_id = p_club and a.email = p.email)   -- former members hidden
  order by lower(p.display_name);
$$;

-- ---------------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------------
revoke execute on function public.is_current_member_profile_listed(integer, uuid) from public, anon, authenticated;
revoke execute on function public.is_visible_member(uuid)       from public, anon;
revoke execute on function public.has_full_view(uuid)            from public, anon;
revoke execute on function public.my_follows()                   from public, anon;
revoke execute on function public.member_recos(uuid)             from public, anon;
revoke execute on function public.member_reco_counts(uuid[])     from public, anon;
revoke execute on function public.member_card(uuid)              from public, anon;
revoke execute on function public.reco_comment_author_view(uuid) from public, anon;
grant execute on function public.reco_comment_author_view(uuid)   to authenticated;
revoke execute on function public.reco_feed()                    from public, anon;
revoke execute on function public.activity_feed(text, integer, timestamptz, integer) from public, anon;
grant execute on function public.is_visible_member(uuid)         to authenticated;
grant execute on function public.has_full_view(uuid)              to authenticated;
grant execute on function public.my_follows()                     to authenticated;
grant execute on function public.member_recos(uuid)               to authenticated;
grant execute on function public.member_reco_counts(uuid[])       to authenticated;
grant execute on function public.member_card(uuid)                to authenticated;
grant execute on function public.reco_feed()                      to authenticated;
grant execute on function public.activity_feed(text, integer, timestamptz, integer) to authenticated;

commit;

notify pgrst, 'reload schema';
