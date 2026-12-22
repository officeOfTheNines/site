-- The Nines members site: complete database schema (several clubs).
--
-- For a BRAND-NEW project: run this whole file in the Supabase SQL Editor. It runs as one
-- transaction and is safe to run again.
-- For a project that is already running: run only the new file(s) in supabase/migrations/ instead.
-- This file always matches the result of running every migration in order.
--
-- Concepts:
--   clubs           = The Nines (1), Les Ronds (2)
--   club_access     = who may open each club's member area, and their role there (one row per club)
--   super_admins    = people who manage every club
--   members         = one login record per person who has signed in
--   profiles        = one shared profile per person (name, phone, photo), used by all their clubs
--   club_profiles   = a person's card in one club (bio, listed, foreign member, show email/phone,
--                     and optionally its own photo for that club, override_photo_path)
--   brigadier_groups / brigadier_group_members = the teams that organise each club's dinners
--   venues          = restaurants, shared across clubs: recommended in Recos and/or hosting club dinners
--   reco_comments   = the recos themselves: author, club posted as, text, who can see it
--                     ('everyone' | 'club' | 'me'); a venue is visible on Recos only through a visible reco
--   club_events     = club dinners: date (no time), optional venue, brigadier group or names, ratings,
--                     and replies status (not_open | open | closed) with an optional deadline
--   club_event_answers = one reply per member per dinner (attending | not attending), set through functions
-- Everything is enforced with row-level security; the publishable (anon) key can read nothing.

begin;

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------

create table if not exists public.clubs (
  id          integer primary key,
  slug        text not null unique,
  name        text not null,
  site_url    text,
  map_url     text,
  created_on  timestamptz not null default now(),
  rating_scale smallint not null default 10,   -- dinner ratings are out of this (The Nines 10, Les Ronds 20)
  map_center_lat   double precision,           -- member map home (centre and zoom); the page falls back to
  map_center_lng   double precision,           -- the club's city when empty
  map_default_zoom smallint,
  constraint clubs_rating_scale check (rating_scale between 1 and 100),
  constraint clubs_map_home check (
    (map_center_lat is null or map_center_lat between -90 and 90)
    and (map_center_lng is null or map_center_lng between -180 and 180)
    and (map_default_zoom is null or map_default_zoom between 1 and 19))
);

-- Access, per club (one row per person per club).
create table if not exists public.club_access (
  club_id        integer not null references public.clubs (id),
  email          text not null,
  role           text not null default 'member',
  needs_profile  boolean not null default true,
  added_by       text,
  added_on       timestamptz not null default now(),
  primary key (club_id, email),
  constraint club_access_role_check  check (role in ('member', 'admin')),
  constraint club_access_email_lower check (email = lower(btrim(email))),
  constraint club_access_email_shape check (email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$')
);

create table if not exists public.super_admins (
  email     text primary key,
  added_by  text,
  added_on  timestamptz not null default now(),
  constraint super_admins_email_lower check (email = lower(btrim(email)))
);

-- Login records: one row per person who has signed in.
create table if not exists public.members (
  id            uuid primary key references auth.users (id) on delete cascade,
  email         text,
  display_name  text,
  created_on    timestamptz not null default now(),
  last_login    timestamptz,
  constraint members_display_name_length check (display_name is null or char_length(display_name) between 1 and 80)
);

-- Shared profile: one per person, used by every club they belong to.
create table if not exists public.profiles (
  id            uuid primary key default gen_random_uuid(),
  email         text not null,
  member_id     uuid references public.members (id) on delete set null,
  display_name  text not null,
  phone         text,
  photo_path    text,
  created_on    timestamptz not null default now(),
  updated_on    timestamptz not null default now(),
  constraint profiles_email_key          unique (email),
  constraint profiles_member_id_key      unique (member_id),
  constraint profiles_email_lower        check (email = lower(btrim(email))),
  constraint profiles_email_shape        check (email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'),
  constraint profiles_display_name_shape check (btrim(display_name) <> '' and char_length(display_name) <= 80),
  constraint profiles_phone_shape        check (phone is null or phone ~ '^[0-9+() .-]{5,30}$'),
  constraint profiles_photo_path         check (photo_path is null or photo_path = id::text || '/avatar.jpg')
);

-- A person's card in one club: what that club's members see, and that club's settings for them.
create table if not exists public.club_profiles (
  club_id            integer not null references public.clubs (id) on delete cascade,
  profile_id         uuid not null references public.profiles (id) on delete cascade,
  bio                text,
  listed             boolean not null default true,
  foreign_member     boolean not null default false,
  show_email         boolean not null default false,
  show_phone         boolean not null default false,
  member_updated_on  timestamptz,   -- last time the person saved this card themselves (null = prompt them)
  created_on         timestamptz not null default now(),
  updated_on         timestamptz not null default now(),
  override_photo_path text,         -- this club's own photo (<profile id>/club-<club id>.jpg); null = main photo
  member_number      integer,       -- the club's membership number (admins only)
  club_role          text,          -- e.g. "Fondateur et président du Diner des Ronds" (admins only)
  occupation         text,
  other_clubs        text[] not null default '{}',
  address            text,          -- home address; other members see it only when show_address
  show_address       boolean not null default false,
  primary key (club_id, profile_id),
  constraint club_profiles_bio_length check (bio is null or char_length(bio) <= 500),
  constraint club_profiles_override_photo_path check (override_photo_path is null
    or override_photo_path = profile_id::text || '/club-' || club_id::text || '.jpg'),
  constraint club_profiles_member_number check (member_number is null or member_number > 0),
  constraint club_profiles_text_lengths check (
    char_length(coalesce(club_role, '')) <= 120 and char_length(coalesce(occupation, '')) <= 200
    and char_length(coalesce(address, '')) <= 300),
  constraint club_profiles_other_clubs check (
    cardinality(other_clubs) <= 12 and char_length(array_to_string(other_clubs, '|')) <= 600)
);
create index if not exists club_profiles_profile_idx on public.club_profiles (profile_id);
create unique index if not exists club_profiles_member_number_idx
  on public.club_profiles (club_id, member_number) where member_number is not null;

-- Brigadier groups: the standing teams (usually 2, rarely 3) that organise a club's dinners.
-- Next step (not built yet): dinners.brigadier_group_id integer references brigadier_groups (id).
create table if not exists public.brigadier_groups (
  id          integer generated always as identity primary key,
  created_on  timestamptz not null default now(),
  club_id     integer not null default 1 references public.clubs (id)
);

create table if not exists public.brigadier_group_members (
  group_id    integer not null references public.brigadier_groups (id) on delete cascade,
  profile_id  uuid    not null references public.profiles (id) on delete cascade,
  added_on    timestamptz not null default now(),
  is_godson   smallint,   -- 0 = godfather (sponsor), 1 = godson, null = an ordinary brigadier group
  primary key (group_id, profile_id),
  constraint brigadier_group_members_is_godson check (is_godson in (0, 1))
);
create index if not exists brigadier_group_members_profile_idx on public.brigadier_group_members (profile_id);

-- ---------------------------------------------------------------------------
-- Clubs and the first admins (left alone if already present)
-- ---------------------------------------------------------------------------

insert into public.clubs (id, slug, name, site_url, map_url, rating_scale, map_center_lat, map_center_lng, map_default_zoom) values
  (1, 'nines',    'The Nines',       'https://www.thenines.club/',           'https://map.thenines.club',   10, 51.5074, -0.1278, 12),
  (2, 'lesronds', 'Dîner des Ronds', 'https://www.thenines.club/lesronds/', 'https://ronds.thenines.club', 20, 48.8566,  2.3522, 12)
on conflict (id) do nothing;

insert into public.super_admins (email, added_by) values ('jbsolanet@gmail.com', 'schema.sql')
on conflict (email) do nothing;

insert into public.club_access (club_id, email, role, needs_profile, added_by) values
  (1, 'office@thenines.club', 'admin', false, 'schema.sql'),
  (1, 'jbsolanet@gmail.com',  'admin', true,  'schema.sql')
on conflict (club_id, email) do nothing;

-- ---------------------------------------------------------------------------
-- Helper functions (SECURITY DEFINER, empty search_path, fully qualified names)
-- ---------------------------------------------------------------------------

-- The signed-in user's confirmed email, lowercased, or null.
create or replace function public.current_confirmed_email()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select lower(u.email)
  from auth.users u
  where u.id = auth.uid()
    and u.email_confirmed_at is not null;
$$;

create or replace function public.is_super_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.super_admins s where s.email = public.current_confirmed_email()
  );
$$;

-- The caller's role in a club: 'admin', 'member', or null (no access). Super admins are admins everywhere.
create or replace function public.my_access(p_club integer)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when public.current_confirmed_email() is null then null
    when not exists (select 1 from public.clubs c where c.id = p_club) then null
    when public.is_super_admin() then 'admin'
    else (select a.role from public.club_access a
          where a.club_id = p_club and a.email = public.current_confirmed_email())
  end;
$$;

create or replace function public.is_member(p_club integer)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.my_access(p_club) is not null;
$$;

create or replace function public.is_admin(p_club integer)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(public.my_access(p_club) = 'admin', false);
$$;

-- True when the caller has access to at least one club.
create or replace function public.has_any_access()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.is_super_admin()
      or exists (select 1 from public.club_access a where a.email = public.current_confirmed_email());
$$;

-- The clubs the caller can open, with their role in each (for club pickers).
create or replace function public.my_clubs()
returns table (club_id integer, slug text, name text, site_url text, map_url text, role text)
language sql
stable
security definer
set search_path = ''
as $$
  select c.id, c.slug, c.name, c.site_url, c.map_url, public.my_access(c.id)
  from public.clubs c
  where public.my_access(c.id) is not null
  order by c.id;
$$;

-- The signed-in person's shared profile id, or null.
create or replace function public.current_profile_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select p.id
  from public.profiles p
  where p.member_id = auth.uid()
    and public.has_any_access();
$$;

-- True when the caller may manage this profile: a super admin, or an admin of a club the person
-- belongs to (has access to, or has a card in).
create or replace function public.can_admin_profile(p_profile uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.is_super_admin()
      or exists (select 1 from public.club_profiles cp
                 where cp.profile_id = p_profile and public.is_admin(cp.club_id))
      or exists (select 1 from public.profiles p
                 join public.club_access a on a.email = p.email
                 where p.id = p_profile and public.is_admin(a.club_id));
$$;

-- '<profile id>/avatar.jpg' (main photo) or '<profile id>/club-<n>.jpg' (a club's own photo)
-- -> the profile id; anything else -> null (never an error).
create or replace function public.profile_id_from_path(p_path text)
returns uuid
language sql
immutable
set search_path = ''
as $$
  select case
    when p_path ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/(avatar|club-[0-9]{1,9})\.jpg$'
      then split_part(p_path, '/', 1)::uuid
  end;
$$;

-- ---------------------------------------------------------------------------
-- Triggers
-- ---------------------------------------------------------------------------

-- Normalise the email and record who added it (the caller, not whatever the page sends).
create or replace function public.club_access_before_insert()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  new.email := lower(btrim(new.email));
  new.added_on := now();
  if auth.uid() is not null then
    new.added_by := (select lower(email) from auth.users where id = auth.uid());
  end if;
  return new;
end;
$$;

-- Stops, per club: removing your own access (from the site), and deleting, demoting or moving the
-- club's last admin. In the SQL editor auth.uid() is null, so the office can still fix things there.
create or replace function public.club_access_protect_admins()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' then
    new.email := lower(btrim(new.email));
  end if;

  if tg_op = 'DELETE'
     and auth.uid() is not null
     and old.email = (select lower(email) from auth.users where id = auth.uid()) then
    raise exception 'You cannot remove your own email address.'
      using errcode = 'P0001', hint = 'nines_self_remove';
  end if;

  if old.role = 'admin'
     and (tg_op = 'DELETE' or new.role <> 'admin' or new.email <> old.email or new.club_id <> old.club_id) then
    -- serialise admin changes per club so two admins cannot remove each other at the same moment
    perform pg_advisory_xact_lock(hashtext('public.club_access.admins'), old.club_id);
    if not exists (
      select 1 from public.club_access
      where club_id = old.club_id and role = 'admin' and email <> old.email
    ) then
      raise exception 'The last admin of this club cannot be removed or demoted. Add another admin first.'
        using errcode = 'P0001', hint = 'nines_last_admin';
    end if;
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;

drop trigger if exists club_access_before_insert on public.club_access;
create trigger club_access_before_insert
  before insert on public.club_access
  for each row execute function public.club_access_before_insert();

drop trigger if exists club_access_protect_admins on public.club_access;
create trigger club_access_protect_admins
  before update or delete on public.club_access
  for each row execute function public.club_access_protect_admins();

-- Shared profile: tidies values. Direct edits from the site by someone who cannot manage the
-- profile keep email and member_id as they were. Runs with the caller's rights so current_user
-- tells the site ('authenticated') apart from the database's own functions and the SQL editor.
create or replace function public.profiles_before_write()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  new.email := lower(btrim(new.email));
  new.display_name := btrim(new.display_name);
  new.phone := nullif(btrim(new.phone), '');
  new.updated_on := now();
  if tg_op = 'INSERT' then
    new.created_on := now();
  elsif current_user = 'authenticated' and not public.can_admin_profile(old.id) then
    new.email := old.email;
    new.member_id := old.member_id;
    new.created_on := old.created_on;
  end if;
  return new;
end;
$$;

drop trigger if exists profiles_before_write on public.profiles;
create trigger profiles_before_write
  before insert or update on public.profiles
  for each row execute function public.profiles_before_write();

-- Club card settings: only that club's admins change listed / foreign_member (members' attempts
-- are kept as they were). Records when the person saves their own card in that club.
create or replace function public.club_profiles_before_write()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  new.bio := nullif(btrim(new.bio), '');
  new.club_role := nullif(btrim(new.club_role), '');
  new.occupation := nullif(btrim(new.occupation), '');
  new.address := nullif(btrim(new.address), '');
  new.other_clubs := coalesce(array(
    select c from (select distinct on (lower(btrim(x))) btrim(x) as c, o
                   from unnest(coalesce(new.other_clubs, '{}'::text[])) with ordinality as u(x, o)
                   where btrim(coalesce(x, '')) <> ''
                   order by lower(btrim(x)), o) d
    order by o), '{}'::text[]);
  new.updated_on := now();
  if tg_op = 'INSERT' then
    new.created_on := now();
    new.member_updated_on := null;
    return new;
  end if;
  if current_user = 'authenticated' and not public.is_admin(old.club_id) then
    new.listed := old.listed;
    new.foreign_member := old.foreign_member;
    new.member_number := old.member_number;
    new.club_role := old.club_role;
  end if;
  new.club_id := old.club_id;
  new.profile_id := old.profile_id;
  new.created_on := old.created_on;
  if auth.uid() is not null
     and (select p.member_id from public.profiles p where p.id = old.profile_id) = auth.uid() then
    new.member_updated_on := now();
  else
    new.member_updated_on := old.member_updated_on;
  end if;
  return new;
end;
$$;

drop trigger if exists club_profiles_before_write on public.club_profiles;
create trigger club_profiles_before_write
  before insert or update on public.club_profiles
  for each row execute function public.club_profiles_before_write();

-- ---------------------------------------------------------------------------
-- Sign-in
-- ---------------------------------------------------------------------------

-- Called by the site after every sign-in. For a caller with access to any club it:
--   1. creates or refreshes their members row (login record);
--   2. links the shared profile with their email, if none is linked to them yet (any login method);
--   3. if a club they belong to needs a card (needs_profile), makes sure a profile exists and that
--      it has a card in each such club (blank cards for new people).
-- Does nothing for people with no access.
create or replace function public.claim_membership()
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  u auth.users%rowtype;
  my_email text;
  default_name text;
  pid uuid;
begin
  if not public.has_any_access() then
    return;
  end if;

  select * into u from auth.users where id = auth.uid();
  my_email := lower(btrim(u.email));
  default_name := left(btrim(coalesce(
    nullif(btrim(u.raw_user_meta_data ->> 'full_name'), ''),
    nullif(btrim(u.raw_user_meta_data ->> 'name'), ''),
    split_part(my_email, '@', 1)
  )), 80);

  insert into public.members (id, email, display_name, last_login)
  values (u.id, my_email, default_name, now())
  on conflict (id) do update
    set email      = excluded.email,
        last_login = excluded.last_login,
        display_name = coalesce(public.members.display_name, excluded.display_name);

  select id into pid from public.profiles where member_id = u.id;
  if pid is null then
    update public.profiles set member_id = u.id
      where email = my_email and member_id is null
      returning id into pid;
  end if;

  if not exists (select 1 from public.club_access where email = my_email and needs_profile) then
    return;
  end if;

  if pid is null then
    insert into public.profiles (email, member_id, display_name)
    values (my_email, u.id, default_name)
    on conflict (email) do nothing   -- a profile for this email is linked to another login: leave it
    returning id into pid;
  end if;
  if pid is null then
    return;
  end if;

  insert into public.club_profiles (club_id, profile_id)
  select a.club_id, pid from public.club_access a
  where a.email = my_email and a.needs_profile
  on conflict do nothing;
end;
$$;

-- ---------------------------------------------------------------------------
-- Directory and co-brigadiers (per club)
-- ---------------------------------------------------------------------------

-- Names of a card's co-brigadiers in one club (listed cards in that club only), in name order.
create or replace function public.co_brigadier_names(p_club integer, p_profile_id uuid)
returns text[]
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(array_agg(distinct other.display_name order by other.display_name), '{}')
  from public.brigadier_groups g
  join public.brigadier_group_members mine on mine.group_id = g.id and mine.profile_id = p_profile_id
  join public.brigadier_group_members theirs
    on theirs.group_id = g.id and theirs.profile_id <> p_profile_id
  join public.profiles other on other.id = theirs.profile_id
  join public.club_profiles ocp on ocp.profile_id = other.id and ocp.club_id = p_club
  where g.club_id = p_club
    and ocp.listed;
$$;

create or replace function public.my_co_brigadiers(p_club integer)
returns text[]
language sql
stable
security definer
set search_path = ''
as $$
  select case when public.current_profile_id() is null or not public.is_member(p_club) then '{}'::text[]
              else public.co_brigadier_names(p_club, public.current_profile_id()) end;
$$;

-- A club's directory: listed cards only. Email and phone appear where the person chose to show
-- them, and always for that club's admins. former_member = no access to this club any more.
-- photo_path = the card's own photo for this club if it has one, otherwise the main photo.
-- Returns nothing to people who are not members of the club.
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
    and ocp.listed;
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
  order by lower(p.display_name);
$$;

-- ---------------------------------------------------------------------------
-- Admin actions (each checks that the caller is an admin of the club it acts on)
-- ---------------------------------------------------------------------------

-- Add a member to a club: access AND their card in that club, in one step. The shared profile is
-- reused if the person already has one (for example from another club). If the email already has
-- access to this club, its role is left as it is (needs_profile is set as asked). Re-adding someone
-- whose access was removed restores access and keeps their card ("listed" set as asked).
-- p_needs_profile = false: access only, no card. Returns the profile id (or null without a card).
create or replace function public.admin_add_member(
  p_club integer,
  p_email text,
  p_display_name text,
  p_role text default 'member',
  p_listed boolean default true,
  p_foreign boolean default false,
  p_needs_profile boolean default true
)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  e text := lower(btrim(p_email));
  pid uuid;
begin
  if not public.is_admin(p_club) then
    raise exception 'Only admins of this club can add members.' using errcode = '42501';
  end if;
  if p_role not in ('member', 'admin') then
    raise exception 'Role must be member or admin.' using errcode = '22023';
  end if;

  insert into public.club_access (club_id, email, role, needs_profile)
  values (p_club, e, p_role, coalesce(p_needs_profile, true))
  on conflict (club_id, email) do update set needs_profile = excluded.needs_profile;

  select id into pid from public.profiles where email = e;
  if not coalesce(p_needs_profile, true) then
    return pid;
  end if;

  if pid is null then
    insert into public.profiles (email, display_name, member_id)
    values (e, p_display_name,
            (select m.id from public.members m
              where lower(m.email) = e
                and not exists (select 1 from public.profiles x where x.member_id = m.id)))
    returning id into pid;
  end if;

  insert into public.club_profiles (club_id, profile_id, listed, foreign_member)
  values (p_club, pid, coalesce(p_listed, true), coalesce(p_foreign, false))
  on conflict (club_id, profile_id) do update set listed = excluded.listed;

  return pid;
end;
$$;

-- Remove access to one club: the person can no longer open that club's member area. Their card in
-- that club is kept (hidden if asked; otherwise shown as "Former member"). Other clubs are untouched.
create or replace function public.admin_remove_access(p_club integer, p_email text, p_hide boolean default true)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  e text := lower(btrim(p_email));
begin
  if not public.is_admin(p_club) then
    raise exception 'Only admins of this club can remove access.' using errcode = '42501';
  end if;
  delete from public.club_access where club_id = p_club and email = e;
  if not found then
    raise exception 'That email is not on this club''s list.' using errcode = 'P0002';
  end if;
  if p_hide then
    update public.club_profiles cp set listed = false
    from public.profiles p
    where cp.profile_id = p.id and cp.club_id = p_club and p.email = e;
  end if;
end;
$$;

-- What "Remove from club" would do, so the page can ask before acting:
--   small_group_ids = this club's brigadier groups that would be left with fewer than 2 members;
--   deletes_profile = the person would then belong to no club, so their shared profile and login
--                     record are deleted too; photo_path = their photo (removed by the page first).
create or replace function public.admin_remove_from_club_preview(p_club integer, p_email text)
returns table (small_group_ids integer[], deletes_profile boolean, photo_path text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  e text := lower(btrim(p_email));
  pid uuid;
begin
  if not public.is_admin(p_club) then
    raise exception 'Only admins of this club can remove members.' using errcode = '42501';
  end if;
  select id into pid from public.profiles where email = e;
  return query
  select
    coalesce((select array_agg(g.id order by g.id)
              from public.brigadier_groups g
              where g.club_id = p_club
                and exists (select 1 from public.brigadier_group_members m where m.group_id = g.id and m.profile_id = pid)
                and (select count(*) from public.brigadier_group_members m where m.group_id = g.id and m.profile_id <> pid) < 2),
             '{}'::integer[]),
    not exists (select 1 from public.club_access a where a.email = e and a.club_id <> p_club)
      and not exists (select 1 from public.club_profiles cp where cp.profile_id = pid and cp.club_id <> p_club),
    (select p.photo_path from public.profiles p where p.id = pid);
end;
$$;

-- Remove from club: deletes, for THIS club only, the person's access, their card and their
-- brigadier group places. A group left with fewer than 2 members is deleted only when
-- p_delete_small_groups is true (the page asks the admin first); otherwise nothing changes.
-- If the person then belongs to no club (no access and no card anywhere), their shared profile and
-- their login record (members) are deleted too. Their Supabase sign-in account itself is not.
create or replace function public.admin_remove_from_club(p_club integer, p_email text, p_delete_small_groups boolean default false)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  e text := lower(btrim(p_email));
  pid uuid;
  small integer[];
begin
  if not public.is_admin(p_club) then
    raise exception 'Only admins of this club can remove members.' using errcode = '42501';
  end if;
  if e = public.current_confirmed_email() then
    raise exception 'You cannot remove yourself. Ask another admin.' using errcode = '42501';
  end if;
  select id into pid from public.profiles where email = e;
  if pid is null and not exists (select 1 from public.club_access where club_id = p_club and email = e) then
    raise exception 'That person is not in this club.' using errcode = 'P0002';
  end if;
  if pid is not null and not exists (select 1 from public.club_profiles where club_id = p_club and profile_id = pid)
     and not exists (select 1 from public.club_access where club_id = p_club and email = e) then
    raise exception 'That person is not in this club.' using errcode = 'P0002';
  end if;

  select array_agg(g.id) into small
  from public.brigadier_groups g
  where g.club_id = p_club
    and exists (select 1 from public.brigadier_group_members m where m.group_id = g.id and m.profile_id = pid)
    and (select count(*) from public.brigadier_group_members m where m.group_id = g.id and m.profile_id <> pid) < 2;
  if small is not null and not coalesce(p_delete_small_groups, false) then
    raise exception 'Removing this person would leave brigadier group(s) % with fewer than two members. Confirm to delete those groups.', array_to_string(small, ', ')
      using errcode = 'P0001', hint = 'nines_small_groups';
  end if;

  -- this club only (the step 1 rules apply: not yourself, never the club's last admin)
  delete from public.club_access where club_id = p_club and email = e;
  if pid is not null then
    delete from public.brigadier_group_members m
      using public.brigadier_groups g
      where m.group_id = g.id and g.club_id = p_club and m.profile_id = pid;
    if small is not null then
      delete from public.brigadier_groups where id = any (small) and club_id = p_club;
    end if;
    delete from public.club_profiles where club_id = p_club and profile_id = pid;
  end if;

  -- belongs to no club any more: delete the shared profile and the login record
  if not exists (select 1 from public.club_access where email = e)
     and (pid is null or not exists (select 1 from public.club_profiles where profile_id = pid)) then
    if pid is not null then
      delete from public.profiles where id = pid;
    end if;
    delete from public.members where lower(email) = e;
  end if;
end;
$$;

-- Change a person's email everywhere (their access in every club and their profile), keeping
-- everything else. The caller must be a super admin, or an admin of every club the person is in.
-- The card is unlinked from the old login unless that login already uses the new email; the next
-- sign-in with the new email links it again.
create or replace function public.admin_change_email(p_old_email text, p_new_email text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  o text := lower(btrim(p_old_email));
  n text := lower(btrim(p_new_email));
  pid uuid;
begin
  if n is null or n !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'The new email address does not look right.' using errcode = '22023';
  end if;
  if o = n then
    raise exception 'The new email is the same as the old one.' using errcode = '22023';
  end if;
  if o = public.current_confirmed_email() then
    raise exception 'You cannot change your own email here. Ask another admin.' using errcode = '42501';
  end if;
  select id into pid from public.profiles where email = o;
  if pid is null and not exists (select 1 from public.club_access where email = o) then
    raise exception 'That email is not on any list and has no card.' using errcode = 'P0002';
  end if;
  if not public.is_super_admin() and (
       exists (select 1 from public.club_access a where a.email = o and not public.is_admin(a.club_id))
    or exists (select 1 from public.club_profiles cp where cp.profile_id = pid and not public.is_admin(cp.club_id))
    or not (exists (select 1 from public.club_access a where a.email = o)
            or exists (select 1 from public.club_profiles cp where cp.profile_id = pid))
  ) then
    raise exception 'This person is also in a club you do not manage. Ask a super admin.' using errcode = '42501';
  end if;
  if exists (select 1 from public.club_access where email = n)
     or exists (select 1 from public.profiles where email = n) then
    raise exception 'The new email is already used by someone else.' using errcode = '23505';
  end if;

  update public.club_access set email = n where email = o;
  update public.profiles p
    set email = n,
        member_id = case
          when p.member_id is not null
               and (select lower(u.email) from auth.users u where u.id = p.member_id) = n
            then p.member_id
          else null
        end
    where p.id = pid;
end;
$$;

-- Creates a brigadier group in a club (p_group_id null) or replaces the members of one.
-- Every member must have a card in that club. Returns the group id.
create or replace function public.admin_save_brigadier_group(p_club integer, p_group_id integer, p_profile_ids uuid[],
                                                             p_is_godson smallint[] default null)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  gid integer := p_group_id;
  ids uuid[] := array(select distinct x from unnest(coalesce(p_profile_ids, '{}'::uuid[])) as x where x is not null);
begin
  if not public.is_admin(p_club) then
    raise exception 'Only admins of this club can change brigadier groups.' using errcode = '42501';
  end if;
  if cardinality(ids) = 0 then
    raise exception 'A brigadier group needs at least one member.' using errcode = '22023';
  end if;
  if (select count(*) from public.club_profiles where club_id = p_club and profile_id = any (ids)) <> cardinality(ids) then
    raise exception 'Everyone in a brigadier group must have a card in this club. Reload and try again.' using errcode = '23503';
  end if;
  if p_is_godson is not null then
    if cardinality(p_is_godson) <> cardinality(p_profile_ids) then
      raise exception 'Godfather / godson values must match the members.' using errcode = '22023';
    end if;
    if exists (select 1 from unnest(p_is_godson) v where v is not null and v not in (0, 1)) then
      raise exception 'Godfather / godson must be 0, 1 or empty.' using errcode = '22023';
    end if;
  end if;

  if gid is null then
    insert into public.brigadier_groups (club_id) values (p_club) returning id into gid;
  elsif not exists (select 1 from public.brigadier_groups where id = gid and club_id = p_club) then
    raise exception 'That brigadier group no longer exists.' using errcode = 'P0002';
  end if;

  delete from public.brigadier_group_members where group_id = gid and not (profile_id = any (ids));
  insert into public.brigadier_group_members (group_id, profile_id)
  select gid, x from unnest(ids) as x
  on conflict do nothing;

  if p_is_godson is not null then
    update public.brigadier_group_members m
    set is_godson = v.r
    from (select distinct on (x) x, r from unnest(p_profile_ids, p_is_godson) with ordinality as u(x, r, o)
          where x is not null order by x, o) v
    where m.group_id = gid and m.profile_id = v.x;
  end if;

  return gid;
end;
$$;

create or replace function public.admin_delete_brigadier_group(p_club integer, p_group_id integer)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if not public.is_admin(p_club) then
    raise exception 'Only admins of this club can change brigadier groups.' using errcode = '42501';
  end if;
  delete from public.brigadier_groups where id = p_group_id and club_id = p_club;
  if not found then
    raise exception 'That brigadier group no longer exists.' using errcode = 'P0002';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- Row-level security
-- ---------------------------------------------------------------------------

alter table public.clubs                   enable row level security;
alter table public.club_access             enable row level security;
alter table public.super_admins            enable row level security;
alter table public.members                 enable row level security;
alter table public.profiles                enable row level security;
alter table public.club_profiles           enable row level security;
alter table public.brigadier_groups        enable row level security;
alter table public.brigadier_group_members enable row level security;

drop policy if exists "signed-in people read clubs" on public.clubs;
create policy "signed-in people read clubs" on public.clubs
  for select to authenticated using (true);

drop policy if exists "club admins read their club's access list" on public.club_access;
drop policy if exists "club admins change access settings"        on public.club_access;
create policy "club admins read their club's access list" on public.club_access
  for select to authenticated using ((select public.is_admin(club_id)));
create policy "club admins change access settings" on public.club_access
  for update to authenticated
  using ((select public.is_admin(club_id)))
  with check ((select public.is_admin(club_id)));

drop policy if exists "super admins read super admins" on public.super_admins;
create policy "super admins read super admins" on public.super_admins
  for select to authenticated using ((select public.is_super_admin()));

drop policy if exists "people read own login record, admins read their members" on public.members;
create policy "people read own login record, admins read their members" on public.members
  for select to authenticated
  using (
    id = (select auth.uid())
    or (select public.is_super_admin())
    or exists (select 1 from public.club_access a where a.email = lower(members.email) and public.is_admin(a.club_id))
  );

drop policy if exists "people read own profile, admins read their members'" on public.profiles;
drop policy if exists "people update own profile, admins their members'"   on public.profiles;
create policy "people read own profile, admins read their members'" on public.profiles
  for select to authenticated
  using (id = (select public.current_profile_id()) or public.can_admin_profile(id));
create policy "people update own profile, admins their members'" on public.profiles
  for update to authenticated
  using (id = (select public.current_profile_id()) or public.can_admin_profile(id))
  with check (id = (select public.current_profile_id()) or public.can_admin_profile(id));

drop policy if exists "people read own club cards, club admins read all" on public.club_profiles;
drop policy if exists "people update own club cards, club admins all"   on public.club_profiles;
create policy "people read own club cards, club admins read all" on public.club_profiles
  for select to authenticated
  using ((profile_id = (select public.current_profile_id()) and public.is_member(club_id)) or public.is_admin(club_id));
create policy "people update own club cards, club admins all" on public.club_profiles
  for update to authenticated
  using ((profile_id = (select public.current_profile_id()) and public.is_member(club_id)) or public.is_admin(club_id))
  with check ((profile_id = (select public.current_profile_id()) and public.is_member(club_id)) or public.is_admin(club_id));

drop policy if exists "club admins read brigadier groups"        on public.brigadier_groups;
drop policy if exists "club admins read brigadier group members" on public.brigadier_group_members;
create policy "club admins read brigadier groups" on public.brigadier_groups
  for select to authenticated using (public.is_admin(club_id));
create policy "club admins read brigadier group members" on public.brigadier_group_members
  for select to authenticated
  using (exists (select 1 from public.brigadier_groups g where g.id = group_id and public.is_admin(g.club_id)));

-- ---------------------------------------------------------------------------
-- Privileges (new tables are not exposed automatically). Nothing for anon.
-- Writes other than those granted here go through the admin functions above.
-- ---------------------------------------------------------------------------

revoke all on table public.clubs, public.club_access, public.super_admins, public.members,
                    public.profiles, public.club_profiles, public.brigadier_groups,
                    public.brigadier_group_members
  from public, anon, authenticated;

grant usage on schema public to authenticated;
grant select on table public.clubs, public.club_access, public.super_admins, public.members,
                      public.profiles, public.club_profiles, public.brigadier_groups,
                      public.brigadier_group_members
  to authenticated;
grant update (needs_profile)                                            on table public.club_access   to authenticated;
grant update (display_name, phone, photo_path)                          on table public.profiles      to authenticated;
grant update (bio, show_email, show_phone, listed, foreign_member, override_photo_path,
              occupation, other_clubs, address, show_address, member_number, club_role) on table public.club_profiles to authenticated;

-- every function: nothing for public or anon
revoke execute on function public.current_confirmed_email()                         from public, anon, authenticated;
revoke execute on function public.co_brigadier_names(integer, uuid)                 from public, anon, authenticated;
revoke execute on function public.member_relations(integer, uuid)                   from public, anon, authenticated;
revoke execute on function public.club_access_before_insert()                       from public, anon, authenticated;
revoke execute on function public.club_access_protect_admins()                      from public, anon, authenticated;
revoke execute on function public.profiles_before_write()                           from public, anon, authenticated;
revoke execute on function public.club_profiles_before_write()                      from public, anon, authenticated;
revoke execute on function public.is_super_admin()                                  from public, anon;
revoke execute on function public.my_access(integer)                                from public, anon;
revoke execute on function public.is_member(integer)                                from public, anon;
revoke execute on function public.is_admin(integer)                                 from public, anon;
revoke execute on function public.has_any_access()                                  from public, anon;
revoke execute on function public.my_clubs()                                        from public, anon;
revoke execute on function public.current_profile_id()                              from public, anon;
revoke execute on function public.can_admin_profile(uuid)                           from public, anon;
revoke execute on function public.profile_id_from_path(text)                        from public, anon;
revoke execute on function public.claim_membership()                                from public, anon;
revoke execute on function public.my_co_brigadiers(integer)                         from public, anon;
revoke execute on function public.directory(integer)                                from public, anon;
revoke execute on function public.admin_add_member(integer, text, text, text, boolean, boolean, boolean) from public, anon;
revoke execute on function public.admin_remove_access(integer, text, boolean)       from public, anon;
revoke execute on function public.admin_remove_from_club_preview(integer, text)     from public, anon;
revoke execute on function public.admin_remove_from_club(integer, text, boolean)    from public, anon;
revoke execute on function public.admin_change_email(text, text)                    from public, anon;
revoke execute on function public.admin_save_brigadier_group(integer, integer, uuid[], smallint[]) from public, anon;
revoke execute on function public.admin_delete_brigadier_group(integer, integer)    from public, anon;

-- signed-in people (row-level security and the checks inside each function still decide)
grant execute on function public.is_super_admin()                                  to authenticated;
grant execute on function public.my_access(integer)                                to authenticated;
grant execute on function public.is_member(integer)                                to authenticated;
grant execute on function public.is_admin(integer)                                 to authenticated;
grant execute on function public.has_any_access()                                  to authenticated;
grant execute on function public.my_clubs()                                        to authenticated;
grant execute on function public.current_profile_id()                              to authenticated;
grant execute on function public.can_admin_profile(uuid)                           to authenticated;
grant execute on function public.profile_id_from_path(text)                        to authenticated;
grant execute on function public.claim_membership()                                to authenticated;
grant execute on function public.my_co_brigadiers(integer)                         to authenticated;
grant execute on function public.directory(integer)                                to authenticated;
grant execute on function public.admin_add_member(integer, text, text, text, boolean, boolean, boolean) to authenticated;
grant execute on function public.admin_remove_access(integer, text, boolean)       to authenticated;
grant execute on function public.admin_remove_from_club_preview(integer, text)     to authenticated;
grant execute on function public.admin_remove_from_club(integer, text, boolean)    to authenticated;
grant execute on function public.admin_change_email(text, text)                    to authenticated;
grant execute on function public.admin_save_brigadier_group(integer, integer, uuid[], smallint[]) to authenticated;
grant execute on function public.admin_delete_brigadier_group(integer, integer)    to authenticated;

-- ---------------------------------------------------------------------------
-- Headshots: a PRIVATE storage bucket. Main photo at <profile id>/avatar.jpg (shared by all the
-- person's clubs); optional club photos at <profile id>/club-<club id>.jpg, shown in that club instead.
-- Shown through signed links that expire after an hour.
-- ---------------------------------------------------------------------------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('headshots', 'headshots', false, 1048576, array['image/jpeg'])
on conflict (id) do update
  set public = false,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "headshots: members view"            on storage.objects;
drop policy if exists "headshots: upload own, admins any"  on storage.objects;
drop policy if exists "headshots: replace own, admins any" on storage.objects;
drop policy if exists "headshots: delete own, admins any"  on storage.objects;
drop policy if exists "headshots: club members view"                      on storage.objects;
drop policy if exists "headshots: upload own, club admins their members'" on storage.objects;
drop policy if exists "headshots: replace own, club admins their members'" on storage.objects;
drop policy if exists "headshots: delete own, club admins their members'" on storage.objects;

create policy "headshots: club members view" on storage.objects
  for select to authenticated
  using (bucket_id = 'headshots' and (select public.has_any_access()));

create policy "headshots: upload own, club admins their members'" on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'headshots'
    and public.profile_id_from_path(name) is not null
    and (public.profile_id_from_path(name) = (select public.current_profile_id())
         or public.can_admin_profile(public.profile_id_from_path(name)))
  );

create policy "headshots: replace own, club admins their members'" on storage.objects
  for update to authenticated
  using (
    bucket_id = 'headshots'
    and public.profile_id_from_path(name) is not null
    and (public.profile_id_from_path(name) = (select public.current_profile_id())
         or public.can_admin_profile(public.profile_id_from_path(name)))
  )
  with check (
    bucket_id = 'headshots'
    and public.profile_id_from_path(name) is not null
    and (public.profile_id_from_path(name) = (select public.current_profile_id())
         or public.can_admin_profile(public.profile_id_from_path(name)))
  );

create policy "headshots: delete own, club admins their members'" on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'headshots'
    and public.profile_id_from_path(name) is not null
    and (public.profile_id_from_path(name) = (select public.current_profile_id())
         or public.can_admin_profile(public.profile_id_from_path(name)))
  );

-- Make the site's API see the changes straight away.
notify pgrst, 'reload schema';

-- ---------------------------------------------------------------------------
-- Recos: members' restaurant recommendations (see migrations/007_recos.sql for the full notes).
-- venues = a restaurant; reco_comments = a member's recommendation of it, posted as one of
-- their clubs, visible to 'everyone' (any club), 'club' (that club) or 'me' (the author).
-- ---------------------------------------------------------------------------

create table if not exists public.venues (
  id           uuid primary key default gen_random_uuid(),
  name         text not null,
  address      text,
  lat          double precision not null,
  lng          double precision not null,
  external_id  text,             -- a map provider's id for the place (e.g. 'osm:N123'), when known
  created_by   uuid references public.profiles (id) on delete set null,
  created_at   timestamptz not null default now(),
  constraint venues_name_shape    check (btrim(name) <> '' and char_length(name) <= 120),
  constraint venues_address_len   check (address is null or char_length(address) <= 300),
  constraint venues_lat_range     check (lat between -90 and 90),
  constraint venues_lng_range     check (lng between -180 and 180),
  constraint venues_external_len  check (external_id is null or char_length(external_id) <= 200)
);
create index if not exists venues_external_idx on public.venues (external_id);

create table if not exists public.reco_comments (
  id          uuid primary key default gen_random_uuid(),
  venue_id    uuid not null references public.venues (id) on delete cascade,
  profile_id  uuid not null references public.profiles (id) on delete cascade,
  club_id     integer not null references public.clubs (id),
  body        text not null,
  visibility  text not null default 'everyone',
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  constraint reco_comments_body_shape  check (btrim(body) <> '' and char_length(body) <= 300),
  constraint reco_comments_visibility  check (visibility in ('everyone', 'club', 'me'))
);
create index if not exists reco_comments_venue_idx   on public.reco_comments (venue_id);
create index if not exists reco_comments_profile_idx on public.reco_comments (profile_id);

alter table public.venues   enable row level security;
alter table public.reco_comments enable row level security;

-- ---------------------------------------------------------------------------
-- Who can see what
-- ---------------------------------------------------------------------------

-- Can the signed-in person see a comment with these settings?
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
    when p_visibility = 'everyone' then true
    when p_visibility = 'club' then public.is_member(p_club)
    else false
  end;
$$;

-- Can the signed-in person see this place? (one visible comment, or they created it)
create or replace function public.can_see_reco_place(p_place uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.has_any_access() and (
    exists (select 1 from public.reco_comments c
            where c.venue_id = p_place and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id))
    or exists (select 1 from public.venues p
               where p.id = p_place and p.created_by is not null and p.created_by = public.current_profile_id())
  );
$$;

-- "Name lower-cased, accents and punctuation removed", for comparing restaurant names.
create or replace function public.reco_name_key(p_name text)
returns text
language sql
immutable
set search_path = ''
as $$
  select regexp_replace(
           translate(lower(coalesce(p_name, '')),
                     'àâäáãåçéèêëíìîïñóòôöõúùûüýÿœæ', 'aaaaaaceeeeiiiinooooouuuuyyoa'),
           '[^a-z0-9]+', '', 'g');
$$;

-- Distance in metres between two points (haversine).
create or replace function public.reco_distance_m(lat1 double precision, lng1 double precision,
                                                  lat2 double precision, lng2 double precision)
returns double precision
language sql
immutable
set search_path = ''
as $$
  select 2 * 6371000 * asin(sqrt(
           power(sin(radians(lat2 - lat1) / 2), 2)
           + cos(radians(lat1)) * cos(radians(lat2)) * power(sin(radians(lng2 - lng1) / 2), 2)));
$$;

-- Does a stored place match what someone is adding? Same provider id, or within about 30 metres
-- with a similar name (equal, or one contained in the other, ignoring case, accents and punctuation).
create or replace function public.reco_place_matches(p_place public.venues, p_name text,
                                                     p_lat double precision, p_lng double precision,
                                                     p_external_id text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select (p_external_id is not null and p_place.external_id = p_external_id)
      or (public.reco_distance_m(p_place.lat, p_place.lng, p_lat, p_lng) <= 30
          and length(public.reco_name_key(p_name)) >= 3
          and (public.reco_name_key(p_place.name) = public.reco_name_key(p_name)
               or strpos(public.reco_name_key(p_place.name), public.reco_name_key(p_name)) > 0
               or strpos(public.reco_name_key(p_name), public.reco_name_key(p_place.name)) > 0));
$$;

-- Duplicate check for the add form: a matching place the viewer can SEE, or nothing.
create or replace function public.find_reco_place(p_name text, p_lat double precision, p_lng double precision,
                                                  p_external_id text default null)
returns table (id uuid, name text, address text, lat double precision, lng double precision)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id, p.name, p.address, p.lat, p.lng
  from public.venues p
  where public.has_any_access()
    and public.reco_place_matches(p, p_name, p_lat, p_lng, nullif(btrim(p_external_id), ''))
    and public.can_see_reco_place(p.id)
  order by (p.external_id is not distinct from nullif(btrim(p_external_id), '')) desc,
           public.reco_distance_m(p.lat, p.lng, p_lat, p_lng)
  limit 1;
$$;

-- Add a reco. Attaches the comment to:
--   1. p_venue_id, when given and visible to the caller (they confirmed "Already recommended");
--   2. otherwise any matching place, visible or not (the caller is told nothing about a hidden one);
--   3. otherwise a new place.
-- The caller must have a profile and belong to p_club. Returns the place id and the comment id.
create or replace function public.add_reco(
  p_club integer,
  p_name text,
  p_address text,
  p_lat double precision,
  p_lng double precision,
  p_external_id text,
  p_body text,
  p_visibility text default 'everyone',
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
  if coalesce(p_visibility, '') not in ('everyone', 'club', 'me') then
    raise exception 'Visibility must be everyone, club or me.' using errcode = '22023';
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
  values (pid, me, p_club, btrim(p_body), p_visibility)
  returning id into cid;

  return query select pid, cid;
end;
$$;

-- "Jean-Baptiste Solanet" -> "Jean-Baptiste S."; "Merry de Dreux-Brézé" -> "Merry D."
create or replace function public.reco_author_label(p_display_name text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  parts text[] := regexp_split_to_array(btrim(coalesce(p_display_name, '')), '\s+');
  i integer;
begin
  if coalesce(array_length(parts, 1), 0) = 0 or parts[1] = '' then
    return 'Member';
  end if;
  if array_length(parts, 1) = 1 then
    return parts[1];
  end if;
  -- the family name's first capitalised word (skips particles such as "de", "van")
  for i in 2 .. array_length(parts, 1) loop
    if left(parts[i], 1) <> lower(left(parts[i], 1)) then
      return parts[1] || ' ' || upper(left(parts[i], 1)) || '.';
    end if;
  end loop;
  return parts[1] || ' ' || upper(left(parts[array_length(parts, 1)], 1)) || '.';
end;
$$;

-- Everything the Recos map shows: the visible places and, for each, its visible comments, with the
-- author shown as "First L." and the club's name. Never emails or phones.
drop function if exists public.reco_feed();   -- its columns grew later (019, 020): replaced, so the file can run again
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
  can_delete    boolean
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
         coalesce(c.profile_id = public.current_profile_id() or public.is_admin(c.club_id), false)
  from public.venues p
  left join public.reco_comments c
    on c.venue_id = p.id and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id)
  left join public.profiles pr on pr.id = c.profile_id
  left join public.clubs cl on cl.id = c.club_id
  where public.has_any_access()
    and public.can_see_reco_place(p.id)
  order by p.name, c.created_at desc nulls last;
$$;

-- ---------------------------------------------------------------------------
-- Triggers
-- ---------------------------------------------------------------------------

-- Tidy text; only body and visibility change after posting.
create or replace function public.reco_comments_before_write()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  new.body := btrim(new.body);
  new.updated_at := now();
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

drop trigger if exists reco_comments_before_write on public.reco_comments;
create trigger reco_comments_before_write
  before insert or update on public.reco_comments
  for each row execute function public.reco_comments_before_write();

-- Deleting the last comment on a place deletes the place.
create or replace function public.reco_comments_after_delete()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- the last reco gone: remove the venue, unless a club event (a dinner) uses it
  delete from public.venues p
  where p.id = old.venue_id
    and not exists (select 1 from public.reco_comments c where c.venue_id = old.venue_id)
    and not exists (select 1 from public.club_events e where e.venue_id = old.venue_id);
  return old;
end;
$$;

drop trigger if exists reco_comments_after_delete on public.reco_comments;
create trigger reco_comments_after_delete
  after delete on public.reco_comments
  for each row execute function public.reco_comments_after_delete();

-- ---------------------------------------------------------------------------
-- Row-level security and privileges
-- ---------------------------------------------------------------------------

drop policy if exists "people see reco places they can see"    on public.venues;
drop policy if exists "people see reco comments they can see"  on public.reco_comments;
drop policy if exists "authors edit their own reco comments"   on public.reco_comments;
drop policy if exists "authors, club admins and super admins delete reco comments" on public.reco_comments;

create policy "people see reco places they can see" on public.venues
  for select to authenticated
  using (public.can_see_reco_place(id));

create policy "people see reco comments they can see" on public.reco_comments
  for select to authenticated
  using (public.can_see_reco_comment(visibility, club_id, profile_id));

create policy "authors edit their own reco comments" on public.reco_comments
  for update to authenticated
  using (profile_id = (select public.current_profile_id()))
  with check (profile_id = (select public.current_profile_id()));

create policy "authors, club admins and super admins delete reco comments" on public.reco_comments
  for delete to authenticated
  using (
    profile_id = (select public.current_profile_id())
    or public.is_admin(club_id)
    or (select public.is_super_admin())
  );

revoke all on table public.venues, public.reco_comments from public, anon, authenticated;
-- places: never who created them or when (that would reveal a place's history)
grant select (id, name, address, lat, lng, external_id) on table public.venues to authenticated;
grant select (id, venue_id, club_id, body, visibility, created_at, updated_at) on table public.reco_comments to authenticated;
grant update (body, visibility) on table public.reco_comments to authenticated;
grant delete on table public.reco_comments to authenticated;
-- new places and comments only through add_reco()

revoke execute on function public.can_see_reco_comment(text, integer, uuid)          from public, anon;
revoke execute on function public.can_see_reco_place(uuid)                           from public, anon;
revoke execute on function public.reco_name_key(text)                                from public, anon, authenticated;
revoke execute on function public.reco_distance_m(double precision, double precision, double precision, double precision) from public, anon, authenticated;
revoke execute on function public.reco_place_matches(public.venues, text, double precision, double precision, text) from public, anon, authenticated;
revoke execute on function public.reco_author_label(text)                            from public, anon, authenticated;
revoke execute on function public.find_reco_place(text, double precision, double precision, text) from public, anon;
revoke execute on function public.add_reco(integer, text, text, double precision, double precision, text, text, text, uuid) from public, anon;
revoke execute on function public.reco_feed()                                        from public, anon;
revoke execute on function public.reco_comments_before_write()                       from public, anon, authenticated;
revoke execute on function public.reco_comments_after_delete()                       from public, anon, authenticated;

grant execute on function public.can_see_reco_comment(text, integer, uuid)          to authenticated;
grant execute on function public.can_see_reco_place(uuid)                           to authenticated;
grant execute on function public.find_reco_place(text, double precision, double precision, text) to authenticated;
grant execute on function public.add_reco(integer, text, text, double precision, double precision, text, text, text, uuid) to authenticated;
grant execute on function public.reco_feed()                                        to authenticated;


-- ---------------------------------------------------------------------------
-- Club events, activity feed and the My clubs | All clubs scope (see migrations/009_activity_feed.sql)
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- Club events (dinners): ready for the two dinner maps' Google Sheets, not used by the site yet.
-- One row per dinner, at a venue (the same venues as Recos, so a restaurant is one pin for both).
-- Brigadiers are stored as the names written at the time (a JSON array of text), so later name
-- changes do not rewrite history. Ratings are out of the club's rating_scale (clubs table: The Nines
-- 10, Les Ronds 20); sheet columns: bottles = wine, plate = food, atmosphere = vibe.
-- Nobody can read or write it from the site yet (no permissions granted): it is filled by the
-- office in the SQL editor or by an import script.
-- ---------------------------------------------------------------------------
create table if not exists public.club_events (
  id            uuid primary key default gen_random_uuid(),
  club_id       integer not null references public.clubs (id),
  venue_id      uuid not null references public.venues (id) on delete restrict,
  event_date    date,                          -- when known
  season        text,                          -- as written in the sheet, e.g. "Season 3"
  month         text,                          -- as written in the sheet, e.g. "March 2025"
  brigadiers    jsonb not null default '[]'::jsonb,   -- ["First Last", ...]
  rating_wine   numeric(5,2),                  -- out of the club's rating_scale (clubs table)
  rating_food   numeric(5,2),
  rating_vibe   numeric(5,2),
  menu_url      text,
  notes         text,
  source_ref    text,                          -- the sheet's own id for the row, for re-runnable imports
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  constraint club_events_brigadiers_shape check (
    jsonb_typeof(brigadiers) = 'array'
    and not jsonb_path_exists(brigadiers, '$[*] ? (@.type() != "string")')),
  constraint club_events_ratings_positive check (coalesce(rating_wine, 0) >= 0 and coalesce(rating_food, 0) >= 0 and coalesce(rating_vibe, 0) >= 0),
  constraint club_events_menu_url      check (menu_url is null or menu_url ~ '^https://'
                                              or menu_url ~ '^menus/[a-z0-9-]+/[A-Za-z0-9._-]+\.(pdf|jpe?g|png|webp|heic)$'),
  constraint club_events_text_lengths  check (char_length(coalesce(season, '')) <= 60 and char_length(coalesce(month, '')) <= 60
                                              and char_length(coalesce(notes, '')) <= 2000 and char_length(coalesce(source_ref, '')) <= 60),
  constraint club_events_source_ref_key unique (club_id, source_ref)
);
create index if not exists club_events_club_date_idx on public.club_events (club_id, event_date desc);
create index if not exists club_events_venue_idx     on public.club_events (venue_id);

create or replace function public.club_events_before_write()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  scale smallint;
begin
  new.season := nullif(btrim(new.season), '');
  new.month := nullif(btrim(new.month), '');
  new.notes := nullif(btrim(new.notes), '');
  new.updated_at := now();
  if tg_op = 'INSERT' then new.created_at := now(); else new.created_at := old.created_at; end if;
  -- ratings may not exceed the club's scale (clubs.rating_scale: 10 for The Nines, 20 for Les Ronds)
  select c.rating_scale into scale from public.clubs c where c.id = new.club_id;
  if greatest(new.rating_wine, new.rating_food, new.rating_vibe) > scale then
    raise exception 'Ratings for this club are out of %.', scale using errcode = '23514';
  end if;
  if new.brigadier_group_id is not null and not exists (
       select 1 from public.brigadier_groups g where g.id = new.brigadier_group_id and g.club_id = new.club_id) then
    raise exception 'That brigadier group belongs to another club.' using errcode = '23514';
  end if;
  return new;
end;
$$;

drop trigger if exists club_events_before_write on public.club_events;
create trigger club_events_before_write
  before insert or update on public.club_events
  for each row execute function public.club_events_before_write();

alter table public.club_events enable row level security;
revoke all on table public.club_events from public, anon, authenticated;
revoke execute on function public.club_events_before_write() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Indexes
-- ---------------------------------------------------------------------------
create index if not exists reco_comments_created_idx       on public.reco_comments (created_at desc, id desc);
create index if not exists reco_comments_venue_created_idx on public.reco_comments (venue_id, created_at, id);
create index if not exists reco_comments_profile_created_idx on public.reco_comments (profile_id, created_at desc);
create index if not exists club_access_email_idx           on public.club_access (email);

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

-- For one comment the signed-in member can see: is it theirs, the author as "First L.", and does the
-- author belong to a club the member belongs to. Returns no row for a comment they cannot see.
-- (Signed-in members cannot read reco_comments.profile_id directly; this gives only these facts.)
create or replace function public.reco_comment_facts(p_comment uuid)
returns table (is_mine boolean, author_label text, shares_club boolean)
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(c.profile_id = public.current_profile_id(), false),
         public.reco_author_label(pr.display_name),
         exists (select 1 from public.club_access a where a.email = pr.email and public.is_member(a.club_id))
  from public.reco_comments c
  join public.profiles pr on pr.id = c.profile_id
  where c.id = p_comment
    and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id);
$$;

-- "Postcode or area" from a free-text address: a UK postcode ("EC1M 4AY"), a French postcode and town
-- ("75011 Paris"), otherwise the last part of the address.
create or replace function public.reco_area(p_address text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_address is null or btrim(p_address) = '' then null
    when p_address ~* '\m[A-Z]{1,2}[0-9][0-9A-Z]?\s*[0-9][A-Z]{2}\M'
      then upper(substring(p_address from '(?i)\m([A-Z]{1,2}[0-9][0-9A-Z]?\s*[0-9][A-Z]{2})\M'))
    when p_address ~ '\m[0-9]{5}\s+[^,]+'
      then btrim(substring(p_address from '\m([0-9]{5}\s+[^,]+)'))
    else left(btrim(regexp_replace(p_address, '^.*,', '')), 40)
  end;
$$;

-- ---------------------------------------------------------------------------
-- The home feed
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- The member's own recos and comments (home page, "My activity"). Not affected by the scope.
-- Whether a comment counts as "added" is judged on the comments the member can see, so it never
-- hints at a hidden earlier comment.
-- ---------------------------------------------------------------------------
create or replace function public.my_reco_activity(
  p_limit  integer     default 20,
  p_before timestamptz default null
)
returns table (
  event_type   text,
  created_at   timestamptz,
  comment_id   uuid,
  venue_id     uuid,
  venue_name   text,
  area         text,
  club_name    text,
  visibility   text,
  stars        smallint,
  price_level  smallint,
  snippet      text,
  image_path   text
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    case when exists (
      select 1 from public.reco_comments e
      where e.venue_id = c.venue_id and (e.created_at, e.id) < (c.created_at, c.id)
        and public.can_see_reco_comment(e.visibility, e.club_id, e.profile_id)
    ) then 'comment_added' else 'reco_added' end,
    c.created_at, c.id, p.id, p.name, public.reco_area(p.address), cl.name, c.visibility,
    null::smallint, null::smallint,
    case when char_length(c.body) > 140 then rtrim(left(c.body, 139)) || '…' else c.body end,
    null::text
  from public.reco_comments c
  join public.venues p on p.id = c.venue_id
  left join public.clubs cl on cl.id = c.club_id
  where public.has_any_access()
    and public.current_profile_id() is not null
    and c.profile_id = public.current_profile_id()
    and (p_before is null or c.created_at < p_before)
  order by c.created_at desc, c.id desc
  limit least(greatest(coalesce(p_limit, 20), 1), 50);
$$;

-- ---------------------------------------------------------------------------
-- The Recos map's "My clubs" view: the restaurants with at least one comment that is the member's own
-- or by a member of their clubs, under the same visibility rules as the feed. ("All clubs" on the map
-- shows every pin the member can see, as before.)
-- ---------------------------------------------------------------------------
create or replace function public.reco_scope_venue_ids(p_scope text default 'my_clubs')
returns setof uuid
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  if p_scope is null or p_scope not in ('my_clubs', 'all_clubs') then
    raise exception 'Scope must be my_clubs or all_clubs.' using errcode = '22023';
  end if;
  return query
  select distinct c.venue_id
  from public.reco_comments c
  cross join lateral public.reco_comment_facts(c.id) f
  where public.has_any_access()
    and (f.is_mine
         or (c.visibility <> 'me'
             and (c.visibility <> 'club' or public.is_member(c.club_id))
             and (f.shares_club or (p_scope = 'all_clubs' and c.visibility = 'everyone'))));
end;
$$;

-- ---------------------------------------------------------------------------
-- Permissions: signed-in people only
-- ---------------------------------------------------------------------------
revoke execute on function public.reco_comment_facts(uuid)                          from public, anon;
revoke execute on function public.reco_area(text)                                   from public, anon;
revoke execute on function public.my_reco_activity(integer, timestamptz)            from public, anon;
revoke execute on function public.reco_scope_venue_ids(text)                        from public, anon;
grant execute on function public.reco_comment_facts(uuid)                           to authenticated;
grant execute on function public.reco_area(text)                                    to authenticated;
grant execute on function public.my_reco_activity(integer, timestamptz)             to authenticated;
grant execute on function public.reco_scope_venue_ids(text)                         to authenticated;

-- ---------------------------------------------------------------------------
-- Dinner menus: private storage bucket, one folder per club (see migrations/010_menus.sql)
-- ---------------------------------------------------------------------------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('menus', 'menus', false, 20971520,
        array['application/pdf', 'image/jpeg', 'image/png', 'image/webp', 'image/heic'])
on conflict (id) do update
  set public = false,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

-- 'nines/1.1.pdf' -> the club whose slug is the first folder (null if none, never an error).
create or replace function public.menu_club_from_path(p_path text)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select c.id from public.clubs c
  where p_path ~ '^[a-z0-9-]+/[A-Za-z0-9._-]+$' and c.slug = split_part(p_path, '/', 1);
$$;

drop policy if exists "menus: club members view" on storage.objects;
create policy "menus: club members view" on storage.objects
  for select to authenticated
  using (
    bucket_id = 'menus'
    and ((select public.is_super_admin()) or public.is_member(public.menu_club_from_path(name)))
  );

revoke execute on function public.menu_club_from_path(text) from public, anon;
grant execute on function public.menu_club_from_path(text) to authenticated;

-- ---------------------------------------------------------------------------
-- Dinner calendar and replies (see migrations/011_dinner_calendar.sql)
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------
alter table public.club_events add column if not exists brigadier_group_id integer
  references public.brigadier_groups (id) on delete set null;
alter table public.club_events add column if not exists rsvp_status text not null default 'not_open';
alter table public.club_events add column if not exists rsvp_deadline timestamptz;
alter table public.club_events drop constraint if exists club_events_rsvp_status;
alter table public.club_events add constraint club_events_rsvp_status check (rsvp_status in ('not_open', 'open', 'closed'));
alter table public.club_events alter column venue_id drop not null;
create index if not exists club_events_group_idx on public.club_events (brigadier_group_id);

alter table public.clubs add column if not exists timezone text not null default 'Europe/London';
update public.clubs set timezone = 'Europe/Paris' where id = 2 and timezone = 'Europe/London';

create table if not exists public.club_event_answers (
  id                 uuid primary key default gen_random_uuid(),
  event_id           uuid not null references public.club_events (id) on delete cascade,
  profile_id         uuid not null references public.profiles (id) on delete cascade,
  answer             text not null,
  first_answered_at  timestamptz not null default now(),
  last_changed_at    timestamptz not null default now(),
  set_by             text not null default 'member',
  locked_by_admin    boolean not null default false,
  constraint club_event_answers_answer check (answer in ('attending', 'not_attending')),
  constraint club_event_answers_set_by check (set_by in ('member', 'admin')),
  constraint club_event_answers_one_per_person unique (event_id, profile_id)
);
create index if not exists club_event_answers_profile_idx on public.club_event_answers (profile_id);

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

-- The club a dinner belongs to (for access rules; members cannot read club_events directly).
create or replace function public.club_event_club(p_event uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select e.club_id from public.club_events e where e.id = p_event;
$$;

-- Is this person a current member of the club (a card in the club and access to it)?
create or replace function public.is_club_member_profile(p_club integer, p_profile uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.club_profiles cp
    join public.profiles p on p.id = cp.profile_id
    where cp.club_id = p_club and cp.profile_id = p_profile
      and exists (select 1 from public.club_access a where a.club_id = p_club and a.email = p.email)
  );
$$;


-- ---------------------------------------------------------------------------
-- Members: reply, and the home page panel
-- ---------------------------------------------------------------------------

-- Reply to a dinner. Returns 'ok', or why not: 'not_member', 'closed', 'deadline_passed', 'locked'.
-- Server time only. A change is allowed only within 1 hour of the FIRST reply and while not locked.
create or replace function public.rsvp_answer(p_event uuid, p_answer text)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  me uuid := public.current_profile_id();
  ev public.club_events%rowtype;
  cur public.club_event_answers%rowtype;
begin
  if p_answer is null or p_answer not in ('attending', 'not_attending') then
    raise exception 'The answer must be attending or not_attending.' using errcode = '22023';
  end if;
  select * into ev from public.club_events where id = p_event;
  if ev.id is null or me is null or not public.is_member(ev.club_id) then
    return 'not_member';
  end if;
  if ev.rsvp_status <> 'open' then
    return 'closed';
  end if;
  if ev.rsvp_deadline is not null and now() >= ev.rsvp_deadline then
    return 'deadline_passed';
  end if;

  insert into public.club_event_answers (event_id, profile_id, answer, first_answered_at, last_changed_at, set_by)
  values (p_event, me, p_answer, now(), now(), 'member')
  on conflict (event_id, profile_id) do nothing;
  if found then
    return 'ok';
  end if;

  select * into cur from public.club_event_answers
  where event_id = p_event and profile_id = me
  for update;
  if cur.locked_by_admin or now() - cur.first_answered_at >= interval '1 hour' then
    return 'locked';
  end if;
  if cur.answer <> p_answer then
    update public.club_event_answers
    set answer = p_answer, last_changed_at = now(), set_by = 'member'
    where id = cur.id;
  end if;
  return 'ok';
end;
$$;

-- The home page panel for one club: the nearest upcoming dinner that is open or closed for replies
-- (event_date today or later in the club's time zone); 'not_open' dinners are never shown. With none,
-- the most recent past dinner that has a venue ("Our last dinner at ..."), date and venue only.
create or replace function public.home_dinner_panel(p_club integer)
returns table (
  kind              text,          -- 'upcoming' or 'last'
  event_id          uuid,
  event_date        date,
  venue_name        text,
  rsvp_status       text,
  rsvp_deadline     timestamptz,
  my_answer         text,
  my_answer_set_by  text,
  locked            boolean,       -- the member can no longer change their reply
  can_answer        boolean,       -- the reply button works right now
  can_change_until  timestamptz,   -- first reply + 1 hour, while the member may still change it
  brigadiers        jsonb          -- [{"short_name": "First L.", "photo_path": "<path>" or null}]
)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  me uuid := public.current_profile_id();
  today date;
  ev public.club_events%rowtype;
  ans public.club_event_answers%rowtype;
  open_now boolean;
begin
  if not public.is_member(p_club) then
    return;
  end if;
  select (now() at time zone c.timezone)::date into today from public.clubs c where c.id = p_club;

  select * into ev from public.club_events e
  where e.club_id = p_club and e.event_date >= today and e.rsvp_status in ('open', 'closed')
  order by e.event_date, e.created_at
  limit 1;

  if ev.id is null then
    return query
    select 'last'::text, e.id, e.event_date, v.name, null::text, null::timestamptz, null::text, null::text,
           null::boolean, false, null::timestamptz, '[]'::jsonb
    from public.club_events e
    join public.venues v on v.id = e.venue_id
    where e.club_id = p_club and e.event_date < today
    order by e.event_date desc, e.created_at desc
    limit 1;
    return;
  end if;

  if me is not null then
    select * into ans from public.club_event_answers a where a.event_id = ev.id and a.profile_id = me;
  end if;
  open_now := ev.rsvp_status = 'open' and (ev.rsvp_deadline is null or now() < ev.rsvp_deadline);

  return query
  select 'upcoming'::text, ev.id, ev.event_date,
         (select v.name from public.venues v where v.id = ev.venue_id),
         ev.rsvp_status, ev.rsvp_deadline,
         ans.answer, ans.set_by,
         case when ans.id is null then false
              else ans.locked_by_admin or now() - ans.first_answered_at >= interval '1 hour' or not open_now end,
         me is not null and open_now
           and (ans.id is null or (not ans.locked_by_admin and now() - ans.first_answered_at < interval '1 hour')),
         case when ans.id is not null and open_now and not ans.locked_by_admin
                   and now() - ans.first_answered_at < interval '1 hour'
              then ans.first_answered_at + interval '1 hour' end,
         case when ev.brigadier_group_id is not null then
           coalesce((select jsonb_agg(jsonb_build_object(
                        'short_name', public.reco_author_label(p.display_name),
                        'photo_path', coalesce(cp.override_photo_path, p.photo_path))
                      order by p.display_name)
                     from public.brigadier_group_members m
                     join public.profiles p on p.id = m.profile_id
                     left join public.club_profiles cp on cp.profile_id = p.id and cp.club_id = ev.club_id
                     where m.group_id = ev.brigadier_group_id), '[]'::jsonb)
         else
           coalesce((select jsonb_agg(jsonb_build_object('short_name', public.reco_author_label(n), 'photo_path', null))
                     from jsonb_array_elements_text(ev.brigadiers) n), '[]'::jsonb)
         end;
end;
$$;

-- ---------------------------------------------------------------------------
-- Admins (club admins of that club only; super admins count as admins of every club)
-- ---------------------------------------------------------------------------

-- Set, force or clear a member's reply. p_answer null clears it. A set reply is locked for the member.
create or replace function public.admin_set_answer(p_event uuid, p_profile uuid, p_answer text)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  club integer := public.club_event_club(p_event);
begin
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can set replies.' using errcode = '42501';
  end if;
  if p_answer is null then
    delete from public.club_event_answers where event_id = p_event and profile_id = p_profile;
    return 'ok';
  end if;
  if p_answer not in ('attending', 'not_attending') then
    raise exception 'The answer must be attending or not_attending.' using errcode = '22023';
  end if;
  if not public.is_club_member_profile(club, p_profile)
     and not exists (select 1 from public.club_event_answers where event_id = p_event and profile_id = p_profile) then
    raise exception 'That person is not a member of this club.' using errcode = 'P0002';
  end if;
  insert into public.club_event_answers (event_id, profile_id, answer, first_answered_at, last_changed_at, set_by, locked_by_admin)
  values (p_event, p_profile, p_answer, now(), now(), 'admin', true)
  on conflict (event_id, profile_id) do update
    set answer = excluded.answer, last_changed_at = now(), set_by = 'admin', locked_by_admin = true;
  return 'ok';
end;
$$;

-- admin_event_answers(event): every member with their reply, the brigadier and Voted flags; defined in step 28 (at the end).

-- Create (p_event null) or edit a dinner: date, optional venue, optional brigadier group.
create or replace function public.admin_save_event(p_club integer, p_event_date date,
                                                   p_venue_id uuid default null,
                                                   p_brigadier_group_id integer default null,
                                                   p_event uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  id_out uuid;
begin
  if not public.is_admin(p_club) then
    raise exception 'Only admins of this club can change its dinners.' using errcode = '42501';
  end if;
  if p_event_date is null then
    raise exception 'Please choose a date.' using errcode = '22023';
  end if;
  if p_venue_id is not null and not exists (select 1 from public.venues v where v.id = p_venue_id) then
    raise exception 'That venue does not exist.' using errcode = 'P0002';
  end if;
  if p_event is null then
    insert into public.club_events (club_id, event_date, venue_id, brigadier_group_id)
    values (p_club, p_event_date, p_venue_id, p_brigadier_group_id)
    returning id into id_out;
  else
    update public.club_events
    set event_date = p_event_date, venue_id = p_venue_id, brigadier_group_id = p_brigadier_group_id
    where id = p_event and club_id = p_club
    returning id into id_out;
    if id_out is null then
      raise exception 'That dinner is not in this club.' using errcode = 'P0002';
    end if;
  end if;
  return id_out;
end;
$$;

create or replace function public.admin_set_rsvp_status(p_event uuid, p_status text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  club integer := public.club_event_club(p_event);
begin
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can change its dinners.' using errcode = '42501';
  end if;
  if p_status is null or p_status not in ('not_open', 'open', 'closed') then
    raise exception 'The status must be not_open, open or closed.' using errcode = '22023';
  end if;
  update public.club_events set rsvp_status = p_status where id = p_event;
end;
$$;

-- p_deadline null removes the deadline.
create or replace function public.admin_set_rsvp_deadline(p_event uuid, p_deadline timestamptz)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  club integer := public.club_event_club(p_event);
begin
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can change its dinners.' using errcode = '42501';
  end if;
  update public.club_events set rsvp_deadline = p_deadline where id = p_event;
end;
$$;

-- admin_club_events(club): the admin list of dinners with reply totals and voting state; defined in step 28 (at the end).

-- Venues an admin may pick for a dinner: those already used by club dinners, plus those they can
-- see through Recos (never a venue known only from someone's private reco).
create or replace function public.admin_venue_options(p_query text)
returns table (id uuid, name text, address text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not exists (select 1 from public.clubs c where public.is_admin(c.id)) then
    raise exception 'Only club admins can choose venues.' using errcode = '42501';
  end if;
  return query
  select v.id, v.name, v.address
  from public.venues v
  where (exists (select 1 from public.club_events e where e.venue_id = v.id) or public.can_see_reco_place(v.id))
    and public.reco_name_key(v.name) like '%' || public.reco_name_key(coalesce(p_query, '')) || '%'
  order by v.name
  limit 20;
end;
$$;

-- The club's brigadier groups with their members' names, for choosing a dinner's group.
create or replace function public.admin_brigadier_group_options(p_club integer)
returns table (id integer, names jsonb)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not public.is_admin(p_club) then
    raise exception 'Only admins of this club can see its groups.' using errcode = '42501';
  end if;
  return query
  select g.id, coalesce((select jsonb_agg(p.display_name order by p.display_name)
                         from public.brigadier_group_members m join public.profiles p on p.id = m.profile_id
                         where m.group_id = g.id), '[]'::jsonb)
  from public.brigadier_groups g
  where g.club_id = p_club
  order by g.id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Row-level security and permissions
-- ---------------------------------------------------------------------------
alter table public.club_event_answers enable row level security;
drop policy if exists "members read their own replies, club admins their club's" on public.club_event_answers;
create policy "members read their own replies, club admins their club's" on public.club_event_answers
  for select to authenticated
  using (profile_id = (select public.current_profile_id()) or public.is_admin(public.club_event_club(event_id)));
revoke all on table public.club_event_answers from public, anon, authenticated;
grant select on table public.club_event_answers to authenticated;   -- rows filtered by the policy above

revoke execute on function public.club_event_club(uuid)                    from public, anon;
revoke execute on function public.is_club_member_profile(integer, uuid)    from public, anon, authenticated;
revoke execute on function public.rsvp_answer(uuid, text)                  from public, anon;
revoke execute on function public.home_dinner_panel(integer)               from public, anon;
revoke execute on function public.admin_set_answer(uuid, uuid, text)       from public, anon;
revoke execute on function public.admin_save_event(integer, date, uuid, integer, uuid) from public, anon;
revoke execute on function public.admin_set_rsvp_status(uuid, text)        from public, anon;
revoke execute on function public.admin_set_rsvp_deadline(uuid, timestamptz) from public, anon;
revoke execute on function public.admin_venue_options(text)                from public, anon;
revoke execute on function public.admin_brigadier_group_options(integer)   from public, anon;
grant execute on function public.club_event_club(uuid)                     to authenticated;
grant execute on function public.rsvp_answer(uuid, text)                   to authenticated;
grant execute on function public.home_dinner_panel(integer)                to authenticated;
grant execute on function public.admin_set_answer(uuid, uuid, text)        to authenticated;
grant execute on function public.admin_save_event(integer, date, uuid, integer, uuid) to authenticated;
grant execute on function public.admin_set_rsvp_status(uuid, text)         to authenticated;
grant execute on function public.admin_set_rsvp_deadline(uuid, timestamptz) to authenticated;
grant execute on function public.admin_venue_options(text)                 to authenticated;
grant execute on function public.admin_brigadier_group_options(integer)    to authenticated;

-- ---------------------------------------------------------------------------
-- Read-only access for Claude: one view, one role that can read nothing else.
-- No emails, phones or ids. The role cannot log in until the office gives it a password in the SQL
-- editor (never in this repo or in a chat): see the README, "Claude's read access to replies".
-- ---------------------------------------------------------------------------
create or replace view public.v_event_answers_for_claude as
select e.event_date, c.name as club, v.name as venue, p.display_name as member,
       a.answer, a.last_changed_at, a.set_by
from public.club_event_answers a
join public.club_events e on e.id = a.event_id
join public.clubs c on c.id = e.club_id
join public.profiles p on p.id = a.profile_id
left join public.venues v on v.id = e.venue_id;

revoke all on table public.v_event_answers_for_claude from public, anon, authenticated;

do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'claude_reader') then
    create role claude_reader nologin;
  end if;
end;
$$;
alter role claude_reader set default_transaction_read_only = on;
alter role claude_reader set statement_timeout = '15s';
grant usage on schema public to claude_reader;
grant select on table public.v_event_answers_for_claude to claude_reader;

-- ---------------------------------------------------------------------------
-- Club dinners on the Recos map; the feed following the current club (see migrations/012_events_map.sql)
-- ---------------------------------------------------------------------------

-- The club's dinners for the map: club_dinner_map, defined with the extra ratings (step 26, at the end).

-- ---------------------------------------------------------------------------
-- Feed: "My clubs" can follow the member's current club
-- ---------------------------------------------------------------------------

-- Is the author of this comment (which the caller can see) a member of that club?
create or replace function public.reco_comment_author_in_club(p_comment uuid, p_club integer)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.reco_comments c
    join public.profiles pr on pr.id = c.profile_id
    join public.club_access a on a.email = pr.email and a.club_id = p_club
    where c.id = p_comment
      and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id)
  );
$$;

drop function if exists public.activity_feed(text, integer, timestamptz, integer);   -- its columns grew later (019): replaced, so the file can run again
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
  image_path   text
)
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  if p_scope is null or p_scope not in ('my_clubs', 'all_clubs') then
    raise exception 'Scope must be my_clubs or all_clubs.' using errcode = '22023';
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
    null::text
  from public.reco_comments c
  cross join lateral public.reco_comment_facts(c.id) f
  join public.venues p on p.id = c.venue_id
  left join public.clubs cl on cl.id = c.club_id
  where public.has_any_access()
    and (p_before is null or c.created_at < p_before)
    and not f.is_mine
    and c.visibility <> 'me'
    and (c.visibility <> 'club' or public.is_member(c.club_id))
    and (case when p_club is null then f.shares_club else public.reco_comment_author_in_club(c.id, p_club) end
         or (p_scope = 'all_clubs' and c.visibility = 'everyone'))
  order by c.created_at desc, c.id desc
  limit least(greatest(coalesce(p_limit, 20), 1), 50);
end;
$$;

revoke execute on function public.reco_comment_author_in_club(uuid, integer)        from public, anon;
revoke execute on function public.activity_feed(text, integer, timestamptz, integer) from public, anon;
grant execute on function public.reco_comment_author_in_club(uuid, integer)         to authenticated;
grant execute on function public.activity_feed(text, integer, timestamptz, integer)  to authenticated;


-- ---------------------------------------------------------------------------
-- Past dinners: attendees (see migrations/016_past_dinner_attendees.sql)
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- Members: the attendees of a past dinner
-- ---------------------------------------------------------------------------
-- Short names ("Jean-Baptiste S.", the brigadiers' rule: reco_author_label), alphabetical, and the
-- total on every row. Nothing for an upcoming dinner (today included), for people who are not members
-- of the dinner's club, or for an unknown dinner. Former members who attended are listed too: they were
-- there. Never 'not_attending' and never people without a reply.
create or replace function public.past_dinner_attendees(p_event uuid)
returns table (
  short_name      text,
  attendee_count  integer
)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  ev_club integer;
  ev_date date;
  today date;
begin
  select e.club_id, e.event_date, (now() at time zone c.timezone)::date
    into ev_club, ev_date, today
  from public.club_events e join public.clubs c on c.id = e.club_id
  where e.id = p_event;
  if ev_club is null or not public.is_member(ev_club) or ev_date >= today then
    return;
  end if;
  return query
  select n.short_name, (count(*) over ())::integer
  from (select public.reco_author_label(p.display_name) as short_name
        from public.club_event_answers a
        join public.profiles p on p.id = a.profile_id
        where a.event_id = p_event and a.answer = 'attending') n
  order by lower(n.short_name), n.short_name;
end;
$$;

-- ---------------------------------------------------------------------------
-- Admins: edit the attendees of a past dinner
-- ---------------------------------------------------------------------------
-- Everyone who can be listed: people with a card in the club (current members and former ones), plus
-- anyone who already has a reply to this dinner. attending = has an 'attending' reply.
create or replace function public.admin_past_attendee_options(p_event uuid)
returns table (
  profile_id    uuid,
  display_name  text,
  is_member     boolean,     -- has access to the club today
  attending     boolean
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
    raise exception 'Only admins of this club can edit attendees.' using errcode = '42501';
  end if;
  return query
  with people as (
    select cp.profile_id as id from public.club_profiles cp where cp.club_id = club
    union
    select a.profile_id from public.club_event_answers a where a.event_id = p_event
  )
  select p.id, p.display_name, public.is_club_member_profile(club, p.id),
         exists (select 1 from public.club_event_answers a
                 where a.event_id = p_event and a.profile_id = p.id and a.answer = 'attending')
  from people pe
  join public.profiles p on p.id = pe.id
  order by lower(p.display_name);
end;
$$;

-- The attendees of a past dinner become exactly p_profile_ids:
--   listed people get an 'attending' reply (set_by 'admin', locked); a new reply is dated the dinner
--     date (midnight, club time), an existing one keeps its first date and its last change is now;
--   'attending' replies of people not listed are removed (they were not there);
--   'not_attending' replies of people not listed are kept as they are.
-- Only past dinners (event_date before today, club time): upcoming dinners keep the Replies screen.
-- Everyone listed needs a card in the club (current or former) or an existing reply to this dinner.
-- Returns the number of attendees after saving.
create or replace function public.admin_save_past_attendees(p_event uuid, p_profile_ids uuid[])
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  club integer;
  ev_date date;
  today date;
  stamp timestamptz;
  ids uuid[] := array(select distinct x from unnest(coalesce(p_profile_ids, '{}'::uuid[])) as x where x is not null);
  n integer;
begin
  select e.club_id, e.event_date, (now() at time zone c.timezone)::date, (e.event_date::timestamp at time zone c.timezone)
    into club, ev_date, today, stamp
  from public.club_events e join public.clubs c on c.id = e.club_id
  where e.id = p_event;
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can edit attendees.' using errcode = '42501';
  end if;
  if ev_date >= today then
    raise exception 'Attendees can only be edited once the dinner has taken place. For an upcoming dinner, use Replies.' using errcode = '22023';
  end if;
  if exists (select 1 from unnest(ids) as x
             where not exists (select 1 from public.club_profiles cp where cp.club_id = club and cp.profile_id = x)
               and not exists (select 1 from public.club_event_answers a where a.event_id = p_event and a.profile_id = x)) then
    raise exception 'Everyone listed must have a card in this club. Reload and try again.' using errcode = '23503';
  end if;

  delete from public.club_event_answers
  where event_id = p_event and answer = 'attending' and not (profile_id = any (ids));

  insert into public.club_event_answers (event_id, profile_id, answer, first_answered_at, last_changed_at, set_by, locked_by_admin)
  select p_event, x, 'attending', stamp, stamp, 'admin', true from unnest(ids) as x
  on conflict (event_id, profile_id) do update
    set answer = 'attending', set_by = 'admin', locked_by_admin = true,
        last_changed_at = case when public.club_event_answers.answer = 'attending'
                               then public.club_event_answers.last_changed_at else now() end;

  select count(*) into n from public.club_event_answers where event_id = p_event and answer = 'attending';
  return n;
end;
$$;

-- ---------------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------------
revoke execute on function public.past_dinner_attendees(uuid)                  from public, anon;
revoke execute on function public.admin_past_attendee_options(uuid)            from public, anon;
revoke execute on function public.admin_save_past_attendees(uuid, uuid[])      from public, anon;
grant execute on function public.past_dinner_attendees(uuid)                   to authenticated;
grant execute on function public.admin_past_attendee_options(uuid)             to authenticated;
grant execute on function public.admin_save_past_attendees(uuid, uuid[])       to authenticated;

-- the one-off load script (secret key, run outside the site): read and add replies; no delete
grant select, insert, update on table public.club_event_answers to service_role;



-- ---------------------------------------------------------------------------
-- Upcoming dinners: reply tally for the brigadiers (see migrations/017_brigadier_tally.sql)
-- ---------------------------------------------------------------------------

create or replace function public.dinner_tally(p_event uuid)
returns table (
  attending      integer,
  not_attending  integer,
  no_answer      integer
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  ev public.club_events%rowtype;
  today date;
  me uuid := public.current_profile_id();
begin
  select * into ev from public.club_events where id = p_event;
  if ev.id is null or me is null or ev.brigadier_group_id is null or not public.is_member(ev.club_id) then
    return;
  end if;
  select (now() at time zone c.timezone)::date into today from public.clubs c where c.id = ev.club_id;
  if ev.event_date < today then
    return;
  end if;
  if not exists (select 1 from public.brigadier_group_members m
                 where m.group_id = ev.brigadier_group_id and m.profile_id = me) then
    return;
  end if;
  return query
  select
    (select count(*)::integer from public.club_event_answers a where a.event_id = ev.id and a.answer = 'attending'),
    (select count(*)::integer from public.club_event_answers a where a.event_id = ev.id and a.answer = 'not_attending'),
    (select count(*)::integer
     from public.club_profiles cp
     join public.profiles p on p.id = cp.profile_id
     where cp.club_id = ev.club_id
       and exists (select 1 from public.club_access x where x.club_id = ev.club_id and x.email = p.email)
       and not exists (select 1 from public.club_event_answers a where a.event_id = ev.id and a.profile_id = cp.profile_id));
end;
$$;

revoke execute on function public.dinner_tally(uuid) from public, anon;
grant execute on function public.dinner_tally(uuid) to authenticated;



-- ---------------------------------------------------------------------------
-- Home: members with the most recos (see migrations/018_top_reco_members.sql)
-- ---------------------------------------------------------------------------

create or replace function public.top_reco_members(p_club integer, p_limit integer default 3)
returns table (
  profile_id    uuid,
  display_name  text,
  photo_path    text,
  reco_count    integer
)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id, p.display_name, coalesce(cp.override_photo_path, p.photo_path), count(c.id)::integer
  from public.club_profiles cp
  join public.profiles p on p.id = cp.profile_id
  join public.reco_comments c on c.profile_id = p.id and c.visibility <> 'me'
  where public.is_member(p_club)
    and cp.club_id = p_club
    and cp.listed
    and exists (select 1 from public.club_access a where a.club_id = p_club and a.email = p.email)
  group by p.id, p.display_name, cp.override_photo_path, p.photo_path
  order by count(c.id) desc, lower(p.display_name)
  limit least(greatest(coalesce(p_limit, 3), 1), 10);
$$;

revoke execute on function public.top_reco_members(integer, integer) from public, anon;
grant execute on function public.top_reco_members(integer, integer) to authenticated;



-- ---------------------------------------------------------------------------
-- Member cards, reco counts and lists, follows (see migrations/019_member_cards_follows.sql)
-- ---------------------------------------------------------------------------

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
drop function if exists public.member_recos(uuid);   -- replaced again below (020)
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
-- Michelin stars on restaurants (see migrations/020_michelin_stars.sql)
-- ---------------------------------------------------------------------------

alter table public.venues add column if not exists michelin_stars smallint;
alter table public.venues drop constraint if exists venues_michelin_stars;
alter table public.venues add constraint venues_michelin_stars check (michelin_stars is null or michelin_stars between 1 and 3);
-- members may read it (venues has column-by-column read rights; the home feed reads it with the member's rights)
grant select (michelin_stars) on table public.venues to authenticated;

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
  followed      boolean,      -- the viewer follows the author
  michelin_stars smallint     -- the restaurant's Michelin stars (null = none recorded)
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
                          where f.follower_id = public.current_profile_id() and f.followed_id = c.profile_id), false),
         p.michelin_stars
  from public.venues p
  left join public.reco_comments c
    on c.venue_id = p.id and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id)
  left join public.profiles pr on pr.id = c.profile_id
  left join public.clubs cl on cl.id = c.club_id
  where public.has_any_access()
    and public.can_see_reco_place(p.id)
  order by p.name, c.created_at desc nulls last;
$$;

drop function if exists public.member_recos(uuid);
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
  created_at  timestamptz,
  michelin_stars smallint
)
language sql
stable
security definer
set search_path = ''
as $$
  select c.id, v.id, v.name, public.reco_area(v.address), v.lat, v.lng, c.body, c.club_id, cl.name, c.created_at, v.michelin_stars
  from public.reco_comments c
  join public.venues v on v.id = c.venue_id
  join public.clubs cl on cl.id = c.club_id
  where c.profile_id = p_profile
    and (public.is_visible_member(p_profile) or p_profile = public.current_profile_id())
    and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id)
  order by c.created_at desc, c.id desc;
$$;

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
    p.michelin_stars,   -- stars = the restaurant's Michelin stars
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

create or replace function public.my_reco_activity(
  p_limit  integer     default 20,
  p_before timestamptz default null
)
returns table (
  event_type   text,
  created_at   timestamptz,
  comment_id   uuid,
  venue_id     uuid,
  venue_name   text,
  area         text,
  club_name    text,
  visibility   text,
  stars        smallint,
  price_level  smallint,
  snippet      text,
  image_path   text
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    case when exists (
      select 1 from public.reco_comments e
      where e.venue_id = c.venue_id and (e.created_at, e.id) < (c.created_at, c.id)
        and public.can_see_reco_comment(e.visibility, e.club_id, e.profile_id)
    ) then 'comment_added' else 'reco_added' end,
    c.created_at, c.id, p.id, p.name, public.reco_area(p.address), cl.name, c.visibility,
    p.michelin_stars, null::smallint,   -- stars = Michelin stars
    case when char_length(c.body) > 140 then rtrim(left(c.body, 139)) || '…' else c.body end,
    null::text
  from public.reco_comments c
  join public.venues p on p.id = c.venue_id
  left join public.clubs cl on cl.id = c.club_id
  where public.has_any_access()
    and public.current_profile_id() is not null
    and c.profile_id = public.current_profile_id()
    and (p_before is null or c.created_at < p_before)
  order by c.created_at desc, c.id desc
  limit least(greatest(coalesce(p_limit, 20), 1), 50);
$$;

revoke execute on function public.reco_feed()          from public, anon;
revoke execute on function public.member_recos(uuid)   from public, anon;
grant execute on function public.reco_feed()           to authenticated;
grant execute on function public.member_recos(uuid)    to authenticated;



-- ---------------------------------------------------------------------------
-- Reco scoring, supports, tags, Michelin distinction, closed (see migrations/021_reco_scoring.sql)
-- ---------------------------------------------------------------------------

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

-- restaurant_scores (function and view) and restaurant_counted_dinners: per viewer since migration 025, defined at the end of this file.

-- ---------------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------------
revoke execute on function public.tags_valid(text[])                    from public, anon;
revoke execute on function public.reco_decay(timestamptz, numeric)      from public, anon;
revoke execute on function public.reco_supports_before_write()          from public, anon, authenticated;
revoke execute on function public.can_see_reco(uuid)                    from public, anon;
revoke execute on function public.can_support_reco(uuid)                from public, anon;
grant execute on function public.can_see_reco(uuid)                     to authenticated;
grant execute on function public.can_support_reco(uuid)                 to authenticated;
grant execute on function public.tags_valid(text[])                     to authenticated;
grant execute on function public.reco_decay(timestamptz, numeric)       to authenticated;


-- Supports list, support photos, map settings for super admins (see migrations/022_reco_supports_photos_settings.sql)

-- ---------------------------------------------------------------------------
-- 1. Supporters: read through reco_supports_list() only
-- ---------------------------------------------------------------------------
revoke select on table public.reco_supports from authenticated;
-- the supporter is always the member who adds the support
alter table public.reco_supports alter column profile_id set default public.current_profile_id();
-- when they went: today / this month / this year / before that
alter table public.reco_supports add column if not exists visited_when text not null default 'day';
alter table public.reco_supports alter column visited_on drop not null;
alter table public.reco_supports drop constraint if exists reco_supports_visited_when;
alter table public.reco_supports add constraint reco_supports_visited_when check (
  (visited_when = 'day'     and visited_on is not null) or
  (visited_when = 'month'   and visited_on is not null and extract(day from visited_on) = 1) or
  (visited_when = 'year'    and visited_on is not null and extract(month from visited_on) = 1 and extract(day from visited_on) = 1) or
  (visited_when = 'earlier' and visited_on is null));
grant insert (visited_when) on table public.reco_supports to authenticated;
grant update (visited_when) on table public.reco_supports to authenticated;
grant select (id, reco_id, visited_on, visited_when, note, photo_path, tags, created_at) on table public.reco_supports to authenticated;

-- the supports on one restaurant's recos that the viewer may see, newest visit first
drop function if exists public.reco_supports_list(uuid);
create or replace function public.reco_supports_list(p_venue uuid)
returns table (
  id            uuid,
  reco_id       uuid,
  visited_on    date,          -- null when visited_when = 'earlier'
  visited_when  text,          -- day | month | year | earlier
  note          text,
  photo_path    text,
  tags          text[],
  created_at    timestamptz,
  author_label  text,          -- "Jean-Baptiste S."
  author_id     uuid,          -- null unless the supporter is a visible member (or the viewer)
  is_mine       boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select s.id, s.reco_id, s.visited_on, s.visited_when, s.note, s.photo_path, s.tags, s.created_at,
         public.reco_author_label(pr.display_name),
         case when public.is_visible_member(s.profile_id) or s.profile_id = public.current_profile_id()
              then s.profile_id end,
         coalesce(s.profile_id = public.current_profile_id(), false)
  from public.reco_supports s
  join public.reco_comments c on c.id = s.reco_id
  left join public.profiles pr on pr.id = s.profile_id
  where public.has_any_access()
    and c.venue_id = p_venue
    and public.can_see_reco_comment(c.visibility, c.club_id, c.profile_id)
  order by s.visited_on desc nulls last, s.created_at desc;
$$;

-- ---------------------------------------------------------------------------
-- 2. Support photos: private bucket, seen with the support
-- ---------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('reco-photos', 'reco-photos', false, 2097152, array['image/jpeg'])
on conflict (id) do update
  set public = false,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

create or replace function public.can_see_support_photo(p_name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.reco_supports s
                 where s.photo_path = p_name and public.can_see_reco(s.reco_id));
$$;

drop policy if exists "reco photos: seen with the support" on storage.objects;
drop policy if exists "reco photos: members upload"        on storage.objects;
drop policy if exists "reco photos: uploader deletes"      on storage.objects;

create policy "reco photos: seen with the support" on storage.objects
  for select to authenticated
  using (bucket_id = 'reco-photos'
         and (owner_id = (select auth.uid())::text or public.can_see_support_photo(name)));

create policy "reco photos: members upload" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'reco-photos'
              and name ~ '^supports/[0-9a-f-]{36}\.jpg$'
              and (select public.current_profile_id()) is not null);

create policy "reco photos: uploader deletes" on storage.objects
  for delete to authenticated
  using (bucket_id = 'reco-photos' and owner_id = (select auth.uid())::text);

-- ---------------------------------------------------------------------------
-- 3. Map and score settings, changed by super admins
-- ---------------------------------------------------------------------------
-- Only the values given change (null = keep). Returns the settings after the change.
create or replace function public.admin_set_reco_settings(
  p_half_life_months numeric default null,
  p_support_weight   numeric default null,
  p_dinner_weight    numeric default null,
  p_score_floor      numeric default null,
  p_pin_spacing_px   integer default null,
  p_cell_px          integer default null,
  p_base_zoom        numeric default null
)
returns setof public.reco_settings
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_super_admin() then
    raise exception 'Only super admins can change the map settings.' using errcode = '42501';
  end if;
  return query
  update public.reco_settings set
    half_life_months = coalesce(p_half_life_months, half_life_months),
    support_weight   = coalesce(p_support_weight,   support_weight),
    dinner_weight    = coalesce(p_dinner_weight,    dinner_weight),
    score_floor      = coalesce(p_score_floor,      score_floor),
    pin_spacing_px   = coalesce(p_pin_spacing_px,   pin_spacing_px),
    cell_px          = coalesce(p_cell_px,          cell_px),
    base_zoom        = coalesce(p_base_zoom,        base_zoom)
  where id = 1
  returning *;
end;
$$;

revoke execute on function public.reco_supports_list(uuid)      from public, anon;
revoke execute on function public.can_see_support_photo(text)   from public, anon;
revoke execute on function public.admin_set_reco_settings(numeric, numeric, numeric, numeric, integer, integer, numeric) from public, anon;
grant execute on function public.reco_supports_list(uuid)       to authenticated;
grant execute on function public.can_see_support_photo(text)    to authenticated;
grant execute on function public.admin_set_reco_settings(numeric, numeric, numeric, numeric, integer, integer, numeric) to authenticated;


-- Which clubs have dined at a Recos restaurant: club and month only (see migrations/023_reco_venue_dinners.sql)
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

-- who supported which reco, for the map's member filter (see migrations/024_reco_supporters.sql)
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


-- Partner clubs, four visibility levels, short names, per-viewer scores (see migrations/025_partner_clubs.sql)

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

-- ===========================================================================
-- STEP 26: extra dinner ratings and each club's own Overall (see migrations/026_dinner_ratings.sql)
-- ===========================================================================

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

-- ===========================================================================
-- STEP 27: the home feed's four views and the author's photo (see migrations/027_feed_scopes.sql)
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1. Partners of one of my clubs
-- ---------------------------------------------------------------------------
create or replace function public.club_partners(p_club integer)
returns table (club_id integer, name text)
language sql
stable
security definer
set search_path = ''
as $$
  select c.id, c.name
  from public.partner_clubs(p_club) x
  join public.clubs c on c.id = x
  where public.has_any_access() and public.is_member(p_club)
  order by c.name;
$$;

-- The author's photo path for the feed's avatar, only with the full view (as the full member card)
create or replace function public.feed_author_photo(p_profile uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select p.photo_path from public.profiles p
  where p.id = p_profile and public.has_full_view(p_profile);
$$;

-- ---------------------------------------------------------------------------
-- 2. Home feed: scopes my_clubs | partner_clubs | all | visible | following ('all_clubs' = visible)
-- ---------------------------------------------------------------------------
drop function if exists public.activity_feed(text, integer, timestamptz, integer);
create or replace function public.activity_feed(
  p_scope  text        default 'my_clubs',
  p_limit  integer     default 20,
  p_before timestamptz default null,
  p_club   integer     default null   -- the member's current club: "my_clubs" = members of this club,
                                      -- "partner_clubs" = the clubs that partner with it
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
  followed     boolean,
  author_photo text        -- the author's photo path when the viewer shares a club with them, else null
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
    coalesce(a.followed, false),
    case when a.author_id is not null then public.feed_author_photo(a.author_id) end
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
          when 'partner_clubs' then case when p_club is null then public.reco_in_scope(s, null, c.club_id, c.visibility)
                                         else c.visibility in ('partners', 'all')
                                              and exists (select 1 from public.club_partners(p_club) x where x.club_id = c.club_id) end
          else public.reco_in_scope(s, null, c.club_id, c.visibility)
        end
  order by c.created_at desc, c.id desc
  limit least(greatest(coalesce(p_limit, 20), 1), 50);
end;
$$;

revoke execute on function public.club_partners(integer)                            from public, anon;
revoke execute on function public.feed_author_photo(uuid)                           from public, anon;
grant execute on function public.feed_author_photo(uuid)                            to authenticated;
revoke execute on function public.activity_feed(text, integer, timestamptz, integer) from public, anon;
grant execute on function public.club_partners(integer)                             to authenticated;
grant execute on function public.activity_feed(text, integer, timestamptz, integer)  to authenticated;

-- ===========================================================================
-- STEP 28: admins edit dinner ratings; attendees vote anonymously (see migrations/028_dinner_voting.sql)
-- ===========================================================================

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

-- The votes: one row per vote number and criterion (food, wine, vibe, then the club's extra codes).
-- No member, no timestamp, no serial id.
create table if not exists public.dinner_ballots (
  event_id  uuid not null references public.club_events (id) on delete cascade,
  code      text not null,
  category  text not null,
  score     numeric(5,2) not null,
  primary key (event_id, code, category),
  constraint dinner_ballots_code check (code ~ '^[A-HJKMNP-Z2-9]{4}-[A-HJKMNP-Z2-9]{4}$'),
  constraint dinner_ballots_category check (category ~ '^[a-z_]{1,30}$'),
  constraint dinner_ballots_score check (score >= 0)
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
  select coalesce(jsonb_object_agg(a.category, a.avg_v), '{}'::jsonb)
  from (select b.category, round(avg(b.score), 2) as avg_v
        from public.club_events e
        join public.dinner_ballots b on b.event_id = e.id
        where e.id = p_event
          and exists (select 1 from public.dinner_criteria(e.club_id) d where d.code = b.category)
        group by b.category) a;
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
    'ballot_count', (select count(distinct b.code)::integer from public.dinner_ballots b where b.event_id = p_event),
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
  select count(distinct b.code)::integer into ballots from public.dinner_ballots b where b.event_id = p_event;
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

-- admin_recompute_from_ballots: removed in step 32 (only admin_save_ratings writes ratings)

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
revoke execute on function public.admin_event_answers(uuid)                      from public, anon;
revoke execute on function public.admin_club_events(integer)                     from public, anon;

grant execute on function public.admin_save_ratings(uuid, jsonb)                 to authenticated;
grant execute on function public.admin_event_ratings(uuid)                       to authenticated;
grant execute on function public.dinner_voting_state(uuid)                       to authenticated;
grant execute on function public.voting_open_dinners(integer)                    to authenticated;
grant execute on function public.cast_dinner_vote(uuid, jsonb)                   to authenticated;
grant execute on function public.admin_set_voting(uuid, boolean)                 to authenticated;
grant execute on function public.admin_close_voting(uuid, boolean)               to authenticated;
grant execute on function public.admin_event_answers(uuid)                       to authenticated;
grant execute on function public.admin_club_events(integer)                      to authenticated;

-- ===========================================================================
-- STEP 29: "Load ratings from votes" (see migrations/029_ratings_from_votes.sql)
-- ===========================================================================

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

-- ===========================================================================
-- STEP 30: dinner photos (see migrations/030_dinner_photos.sql)
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1. Bucket and storage rules
-- ---------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('dinner-photos', 'dinner-photos', false, 5242880, array['image/jpeg'])
on conflict (id) do update
  set public = false,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

-- 'nines/<dinner id>/<id>.jpg' -> the club, when the slug is that club's and the dinner is one of its
-- dinners; null otherwise (never an error).
create or replace function public.dinner_photo_club(p_path text)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select c.id
  from public.clubs c
  join public.club_events e on e.club_id = c.id
  where p_path ~ '^[a-z0-9-]+/[0-9a-f-]{36}/[0-9a-f-]{36}\.jpg$'
    and c.slug = split_part(p_path, '/', 1)
    and e.id::text = split_part(p_path, '/', 2);
$$;

drop policy if exists "dinner photos: club members view"  on storage.objects;
drop policy if exists "dinner photos: club admins add"    on storage.objects;
drop policy if exists "dinner photos: club admins change" on storage.objects;
drop policy if exists "dinner photos: club admins delete" on storage.objects;

create policy "dinner photos: club members view" on storage.objects
  for select to authenticated
  using (bucket_id = 'dinner-photos' and public.is_member(public.dinner_photo_club(name)));

create policy "dinner photos: club admins add" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'dinner-photos' and public.is_admin(public.dinner_photo_club(name)));

create policy "dinner photos: club admins change" on storage.objects
  for update to authenticated
  using (bucket_id = 'dinner-photos' and public.is_admin(public.dinner_photo_club(name)))
  with check (bucket_id = 'dinner-photos' and public.is_admin(public.dinner_photo_club(name)));

create policy "dinner photos: club admins delete" on storage.objects
  for delete to authenticated
  using (bucket_id = 'dinner-photos' and public.is_admin(public.dinner_photo_club(name)));

-- ---------------------------------------------------------------------------
-- 2. The photos of a dinner
-- ---------------------------------------------------------------------------
create table if not exists public.club_event_photos (
  id          uuid primary key default gen_random_uuid(),
  event_id    uuid not null references public.club_events (id) on delete cascade,
  path        text not null unique,
  caption     text,
  position    smallint not null default 0,
  added_by    uuid references public.profiles (id) on delete set null,
  created_at  timestamptz not null default now(),
  constraint club_event_photos_caption check (caption is null or char_length(caption) <= 200),
  constraint club_event_photos_path check (path ~ '^[a-z0-9-]+/[0-9a-f-]{36}/[0-9a-f-]{36}\.jpg$')
);
create index if not exists club_event_photos_event_idx on public.club_event_photos (event_id, position);
alter table public.club_event_photos enable row level security;
revoke all on table public.club_event_photos from public, anon, authenticated;

-- positions 0, 1, 2... in the current order (internal)
create or replace function public.dinner_photos_renumber(p_event uuid)
returns void
language sql
volatile
security definer
set search_path = ''
as $$
  update public.club_event_photos p set position = x.rn
  from (select id, (row_number() over (order by position, created_at, id) - 1)::smallint as rn
        from public.club_event_photos where event_id = p_event) x
  where p.id = x.id and p.position is distinct from x.rn;
$$;

create or replace function public.dinner_photos(p_event uuid)
returns table (id uuid, path text, caption text, "position" smallint)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  club integer := public.club_event_club(p_event);
begin
  if club is null or not public.is_member(club) then
    return;
  end if;
  return query
  select p.id, p.path, p.caption, p.position
  from public.club_event_photos p
  where p.event_id = p_event
  order by p.position, p.created_at, p.id;
end;
$$;

-- After the page has uploaded the file to <club slug>/<dinner id>/<id>.jpg.
create or replace function public.admin_add_dinner_photo(p_event uuid, p_path text, p_caption text default null)
returns table (id uuid, path text, caption text, "position" smallint)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  club integer;
  ev_date date;
  today date;
  slug text;
  n integer;
  cap text := nullif(btrim(coalesce(p_caption, '')), '');
  new_id uuid;
begin
  select e.club_id, e.event_date, (now() at time zone c.timezone)::date, c.slug into club, ev_date, today, slug
  from public.club_events e join public.clubs c on c.id = e.club_id
  where e.id = p_event
  for update of e;
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can add photos to its dinners.' using errcode = '42501';
  end if;
  if ev_date is null or ev_date > today then
    raise exception 'Photos can be added from the day of the dinner.' using errcode = '22023';
  end if;
  if p_path is null or p_path !~ ('^' || slug || '/' || p_event::text || '/[0-9a-f-]{36}\.jpg$') then
    raise exception 'That photo is not in this dinner''s folder.' using errcode = '22023';
  end if;
  if not exists (select 1 from storage.objects o where o.bucket_id = 'dinner-photos' and o.name = p_path) then
    raise exception 'The photo file was not found. Please upload it again.' using errcode = 'P0002';
  end if;
  if char_length(coalesce(cap, '')) > 200 then
    raise exception 'A caption can have up to 200 characters.' using errcode = '22023';
  end if;
  select count(*)::integer into n from public.club_event_photos p where p.event_id = p_event;
  if n >= 30 then
    raise exception 'A dinner can have up to 30 photos.' using errcode = '22023';
  end if;
  insert into public.club_event_photos (event_id, path, caption, position, added_by)
  values (p_event, p_path, cap, n, public.current_profile_id())
  returning club_event_photos.id into new_id;
  return query select p.id, p.path, p.caption, p.position from public.club_event_photos p where p.id = new_id;
end;
$$;

-- Caption (null = keep; '' = remove) and/or position (null = keep; 0 = first, the cover).
create or replace function public.admin_update_dinner_photo(p_id uuid, p_caption text default null, p_position integer default null)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  ev uuid;
  n integer;
  target integer;
  cap text;
begin
  select p.event_id into ev from public.club_event_photos p where p.id = p_id;
  if ev is null or not public.is_admin(public.club_event_club(ev)) then
    raise exception 'Only admins of this club can change its dinner photos.' using errcode = '42501';
  end if;
  perform 1 from public.club_events e where e.id = ev for update;
  if p_caption is not null then
    cap := nullif(btrim(p_caption), '');
    if char_length(coalesce(cap, '')) > 200 then
      raise exception 'A caption can have up to 200 characters.' using errcode = '22023';
    end if;
    update public.club_event_photos set caption = cap where id = p_id;
  end if;
  if p_position is not null then
    perform public.dinner_photos_renumber(ev);
    select count(*)::integer into n from public.club_event_photos where event_id = ev;
    target := greatest(0, least(p_position, n - 1));
    -- take it out, shift the others, put it back at the target
    update public.club_event_photos set position = -1 where id = p_id;
    perform public.dinner_photos_renumber(ev);   -- it is now 0, the others 1..n-1
    update public.club_event_photos set position = position - 1 where event_id = ev and id <> p_id and position <= target;
    update public.club_event_photos set position = target where id = p_id;
  end if;
end;
$$;

create or replace function public.admin_delete_dinner_photo(p_id uuid)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  ev uuid;
  file text;
begin
  select p.event_id, p.path into ev, file from public.club_event_photos p where p.id = p_id;
  if ev is null or not public.is_admin(public.club_event_club(ev)) then
    raise exception 'Only admins of this club can change its dinner photos.' using errcode = '42501';
  end if;
  perform 1 from public.club_events e where e.id = ev for update;
  delete from public.club_event_photos where id = p_id;
  perform public.dinner_photos_renumber(ev);
  return file;
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Grants
-- ---------------------------------------------------------------------------
revoke execute on function public.dinner_photo_club(text)                         from public, anon;
revoke execute on function public.dinner_photos_renumber(uuid)                    from public, anon, authenticated;
revoke execute on function public.dinner_photos(uuid)                             from public, anon;
revoke execute on function public.admin_add_dinner_photo(uuid, text, text)        from public, anon;
revoke execute on function public.admin_update_dinner_photo(uuid, text, integer)  from public, anon;
revoke execute on function public.admin_delete_dinner_photo(uuid)                 from public, anon;
grant execute on function public.dinner_photo_club(text)                          to authenticated;   -- used by the storage rules
grant execute on function public.dinner_photos(uuid)                              to authenticated;
grant execute on function public.admin_add_dinner_photo(uuid, text, text)         to authenticated;
grant execute on function public.admin_update_dinner_photo(uuid, text, integer)   to authenticated;
grant execute on function public.admin_delete_dinner_photo(uuid)                  to authenticated;

-- ===========================================================================
-- STEP 31: "Show votes" (see migrations/031_show_votes.sql); admin_dinner_votes is defined in step 32
-- ===========================================================================

-- ===========================================================================
-- STEP 32: the admin dinner dashboard (see migrations/032_dinner_dashboard.sql)
-- ===========================================================================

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


commit;

-- ===========================================================================
-- STEP 33: The WONs let brigadiers vote on their own dinner (see migrations/033_wons_brigadiers_vote.sql)
-- ===========================================================================
update public.clubs set brigadiers_vote = true where slug = 'wons';

-- ===========================================================================
-- STEP 34: each club can rename Plate / Bottles / Atmosphere (see migrations/034_rating_names.sql)
-- ===========================================================================
-- 1. The club's own names, e.g. {"wine": "Drinks"}. A missing key keeps the default name.
alter table public.clubs add column if not exists rating_labels jsonb not null default '{}'::jsonb;

alter table public.clubs drop constraint if exists clubs_rating_labels;
alter table public.clubs add constraint clubs_rating_labels check (
  jsonb_typeof(rating_labels) = 'object'
  and rating_labels - array['food', 'wine', 'vibe'] = '{}'::jsonb
  and (not rating_labels ? 'food' or (jsonb_typeof(rating_labels->'food') = 'string' and length(btrim(rating_labels->>'food')) between 1 and 30))
  and (not rating_labels ? 'wine' or (jsonb_typeof(rating_labels->'wine') = 'string' and length(btrim(rating_labels->>'wine')) between 1 and 30))
  and (not rating_labels ? 'vibe' or (jsonb_typeof(rating_labels->'vibe') = 'string' and length(btrim(rating_labels->>'vibe')) between 1 and 30))
);

-- 2. The criteria list (used by voting, the ratings form, the dashboard and the vote checks):
--    the club's own name when it has one. Same codes, same order, same return type.
create or replace function public.dinner_criteria(p_club integer)
returns table (code text, label text, ord integer)
language sql
stable
security definer
set search_path = ''
as $$
  select * from (
    select b.code, coalesce(nullif(btrim(c.rating_labels->>b.code), ''), b.label) as label, b.ord
    from (values ('food', 'Plate', -3), ('wine', 'Bottles', -2), ('vibe', 'Atmosphere', -1)) b(code, label, ord)
    left join public.clubs c on c.id = p_club
    union all
    select x.code, x.label, x.position from public.club_extra_ratings x where x.club_id = p_club
  ) d
  order by 3, 1;
$$;
revoke execute on function public.dinner_criteria(integer) from public, anon, authenticated;

-- 3. The WONs vote on Drinks rather than Bottles.
update public.clubs set rating_labels = rating_labels || '{"wine": "Drinks"}'::jsonb where slug = 'wons';

-- ===========================================================================
-- STEP 35: club admins upload menus from the dinner dashboard (see migrations/035_menu_upload.sql)
-- ===========================================================================
-- 1. Storage: admins of the club (super admins: every club) add, replace and remove files in its folder.
drop policy if exists "menus: club admins upload"  on storage.objects;
drop policy if exists "menus: club admins replace" on storage.objects;
drop policy if exists "menus: club admins delete"  on storage.objects;
create policy "menus: club admins upload" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'menus' and public.is_admin(public.menu_club_from_path(name)));
create policy "menus: club admins replace" on storage.objects
  for update to authenticated
  using (bucket_id = 'menus' and public.is_admin(public.menu_club_from_path(name)))
  with check (bucket_id = 'menus' and public.is_admin(public.menu_club_from_path(name)));
create policy "menus: club admins delete" on storage.objects
  for delete to authenticated
  using (bucket_id = 'menus' and public.is_admin(public.menu_club_from_path(name)));

-- 2. The dinner's menu as the dashboard shows it: an https link, a path "menus/<club slug>/<file>", or null.
create or replace function public.admin_event_menu(p_event uuid)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  club integer := public.club_event_club(p_event);
begin
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can manage its menus.' using errcode = '42501';
  end if;
  return (select e.menu_url from public.club_events e where e.id = p_event);
end;
$$;

-- 3. Set or clear the dinner's menu. A file must be in the dinner's own club folder.
create or replace function public.admin_set_menu(p_event uuid, p_menu text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  club integer := public.club_event_club(p_event);
  slug text;
  m text := nullif(btrim(coalesce(p_menu, '')), '');
begin
  if club is null or not public.is_admin(club) then
    raise exception 'Only admins of this club can manage its menus.' using errcode = '42501';
  end if;
  select c.slug into slug from public.clubs c where c.id = club;
  if m is not null and m !~ '^https://' and not (m like 'menus/' || slug || '/%' and m ~ '^menus/[a-z0-9-]+/[A-Za-z0-9._-]+\.(pdf|jpe?g|png|webp|heic)$') then
    raise exception 'The menu must be a file in this club''s folder or an https link.' using errcode = '22023';
  end if;
  update public.club_events set menu_url = m where id = p_event;
  return m;
end;
$$;

revoke execute on function public.admin_event_menu(uuid)     from public, anon;
revoke execute on function public.admin_set_menu(uuid, text) from public, anon;
grant execute on function public.admin_event_menu(uuid)      to authenticated;
grant execute on function public.admin_set_menu(uuid, text)  to authenticated;

-- ===========================================================================
-- STEP 36: brigadiers add photos to their own dinner (see migrations/036_brigadier_photos.sql)
-- ===========================================================================
-- 1. Is the signed-in member one of this dinner's brigadiers? (a member of its club, in its brigadier group)
create or replace function public.i_am_dinner_brigadier(p_event uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(public.is_member(public.club_event_club(p_event))
                  and public.is_dinner_brigadier(p_event, public.current_profile_id()), false);
$$;

-- '<club slug>/<dinner id>/<id>.jpg' -> the dinner, when it is one of that club's dinners (null otherwise)
create or replace function public.dinner_photo_event(p_path text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select e.id
  from public.clubs c
  join public.club_events e on e.club_id = c.id
  where p_path ~ '^[a-z0-9-]+/[0-9a-f-]{36}/[0-9a-f-]{36}\.jpg$'
    and c.slug = split_part(p_path, '/', 1)
    and e.id::text = split_part(p_path, '/', 2);
$$;

-- is this file one of a dinner's photos? (the storage rules cannot read club_event_photos themselves)
create or replace function public.dinner_photo_listed(p_path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.club_event_photos p where p.path = p_path);
$$;

-- 2. Storage: a brigadier uploads to their dinner's folder, and removes a file there only once it is no
-- longer one of the dinner's photos (after admin_delete_dinner_photo, or when recording it failed).
-- The admin rules (step 30) are unchanged.
drop policy if exists "dinner photos: brigadiers add"    on storage.objects;
drop policy if exists "dinner photos: brigadiers delete" on storage.objects;
create policy "dinner photos: brigadiers add" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'dinner-photos' and public.i_am_dinner_brigadier(public.dinner_photo_event(name)));
create policy "dinner photos: brigadiers delete" on storage.objects
  for delete to authenticated
  using (bucket_id = 'dinner-photos' and public.i_am_dinner_brigadier(public.dinner_photo_event(name))
         and not public.dinner_photo_listed(name));

-- 3. What the signed-in member may do with a dinner's photos: can_add (admin of its club, or one of its
-- brigadiers, from the day of the dinner), is_admin, and mine (the photos they added).
create or replace function public.dinner_photo_rights(p_event uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  club integer := public.club_event_club(p_event);
  admin boolean;
  brig boolean;
  started boolean;
begin
  if club is null or not public.is_member(club) then
    return jsonb_build_object('can_add', false, 'is_admin', false, 'is_brigadier', false, 'mine', '[]'::jsonb);
  end if;
  admin := public.is_admin(club);
  brig := public.i_am_dinner_brigadier(p_event);
  select e.event_date <= (now() at time zone c.timezone)::date into started
  from public.club_events e join public.clubs c on c.id = e.club_id where e.id = p_event;
  return jsonb_build_object(
    'can_add', coalesce(started, false) and (admin or brig),
    'is_admin', admin, 'is_brigadier', brig,
    'mine', coalesce((select jsonb_agg(p.id) from public.club_event_photos p
                      where p.event_id = p_event and p.added_by = public.current_profile_id()), '[]'::jsonb));
end;
$$;

-- the club's dinners (from the day of the dinner) where the signed-in member is a brigadier: their dinner
-- cards on the map get "Add photos"
create or replace function public.my_brigadier_dinners(p_club integer)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select e.id
  from public.club_events e
  join public.clubs c on c.id = e.club_id
  join public.brigadier_group_members m on m.group_id = e.brigadier_group_id
  where e.club_id = p_club and public.is_member(p_club)
    and m.profile_id = public.current_profile_id()
    and e.event_date <= (now() at time zone c.timezone)::date;
$$;

-- 4. Add / caption and order / delete: admins of the club, or the dinner's brigadiers
--    (brigadiers delete only the photos they added)
create or replace function public.admin_add_dinner_photo(p_event uuid, p_path text, p_caption text default null)
returns table (id uuid, path text, caption text, "position" smallint)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  club integer;
  ev_date date;
  today date;
  slug text;
  n integer;
  cap text := nullif(btrim(coalesce(p_caption, '')), '');
  new_id uuid;
begin
  select e.club_id, e.event_date, (now() at time zone c.timezone)::date, c.slug into club, ev_date, today, slug
  from public.club_events e join public.clubs c on c.id = e.club_id
  where e.id = p_event
  for update of e;
  if club is null or not (public.is_admin(club) or public.i_am_dinner_brigadier(p_event)) then
    raise exception 'Only admins of this club and the dinner''s brigadiers can add photos to it.' using errcode = '42501';
  end if;
  if ev_date is null or ev_date > today then
    raise exception 'Photos can be added from the day of the dinner.' using errcode = '22023';
  end if;
  if p_path is null or p_path !~ ('^' || slug || '/' || p_event::text || '/[0-9a-f-]{36}\.jpg$') then
    raise exception 'That photo is not in this dinner''s folder.' using errcode = '22023';
  end if;
  if not exists (select 1 from storage.objects o where o.bucket_id = 'dinner-photos' and o.name = p_path) then
    raise exception 'The photo file was not found. Please upload it again.' using errcode = 'P0002';
  end if;
  if char_length(coalesce(cap, '')) > 200 then
    raise exception 'A caption can have up to 200 characters.' using errcode = '22023';
  end if;
  select count(*)::integer into n from public.club_event_photos p where p.event_id = p_event;
  if n >= 30 then
    raise exception 'A dinner can have up to 30 photos.' using errcode = '22023';
  end if;
  insert into public.club_event_photos (event_id, path, caption, position, added_by)
  values (p_event, p_path, cap, n, public.current_profile_id())
  returning club_event_photos.id into new_id;
  return query select p.id, p.path, p.caption, p.position from public.club_event_photos p where p.id = new_id;
end;
$$;

create or replace function public.admin_update_dinner_photo(p_id uuid, p_caption text default null, p_position integer default null)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  ev uuid;
  n integer;
  target integer;
  cap text;
begin
  select p.event_id into ev from public.club_event_photos p where p.id = p_id;
  if ev is null or not (public.is_admin(public.club_event_club(ev)) or public.i_am_dinner_brigadier(ev)) then
    raise exception 'Only admins of this club and the dinner''s brigadiers can change its photos.' using errcode = '42501';
  end if;
  perform 1 from public.club_events e where e.id = ev for update;
  if p_caption is not null then
    cap := nullif(btrim(p_caption), '');
    if char_length(coalesce(cap, '')) > 200 then
      raise exception 'A caption can have up to 200 characters.' using errcode = '22023';
    end if;
    update public.club_event_photos set caption = cap where id = p_id;
  end if;
  if p_position is not null then
    perform public.dinner_photos_renumber(ev);
    select count(*)::integer into n from public.club_event_photos where event_id = ev;
    target := greatest(0, least(p_position, n - 1));
    -- take it out, shift the others, put it back at the target
    update public.club_event_photos set position = -1 where id = p_id;
    perform public.dinner_photos_renumber(ev);   -- it is now 0, the others 1..n-1
    update public.club_event_photos set position = position - 1 where event_id = ev and id <> p_id and position <= target;
    update public.club_event_photos set position = target where id = p_id;
  end if;
end;
$$;

create or replace function public.admin_delete_dinner_photo(p_id uuid)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  ev uuid;
  file text;
  owner uuid;
begin
  select p.event_id, p.path, p.added_by into ev, file, owner from public.club_event_photos p where p.id = p_id;
  -- brigadiers: only the photos they added
  if ev is null or not (public.is_admin(public.club_event_club(ev))
                        or (public.i_am_dinner_brigadier(ev) and owner = public.current_profile_id())) then
    raise exception 'Only admins of this club can delete this photo (brigadiers: the photos they added).' using errcode = '42501';
  end if;
  perform 1 from public.club_events e where e.id = ev for update;
  delete from public.club_event_photos where id = p_id;
  perform public.dinner_photos_renumber(ev);
  return file;
end;
$$;

revoke execute on function public.i_am_dinner_brigadier(uuid)  from public, anon;
revoke execute on function public.dinner_photo_event(text)     from public, anon;
revoke execute on function public.dinner_photo_listed(text)    from public, anon;
revoke execute on function public.dinner_photo_rights(uuid)    from public, anon;
revoke execute on function public.my_brigadier_dinners(integer) from public, anon;
grant execute on function public.i_am_dinner_brigadier(uuid)   to authenticated;
grant execute on function public.dinner_photo_event(text)      to authenticated;   -- used by the storage rules
grant execute on function public.dinner_photo_listed(text)     to authenticated;   -- used by the storage rules
grant execute on function public.dinner_photo_rights(uuid)     to authenticated;
grant execute on function public.my_brigadier_dinners(integer) to authenticated;

-- ===========================================================================
-- STEP 37: the site moves to www.thenines.club (see migrations/037_www_address.sql)
-- ===========================================================================
update public.clubs
set site_url = replace(site_url, 'https://site.thenines.club/', 'https://www.thenines.club/')
where site_url like 'https://site.thenines.club/%';
