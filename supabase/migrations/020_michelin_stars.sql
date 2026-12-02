-- ===========================================================================
-- STEP 20: Michelin stars on restaurants
-- ===========================================================================
--
-- Run once in the Supabase SQL Editor, after 019. Safe to run again. Adds one column to venues (empty for
-- every restaurant) and replaces four functions so pages get it; no row is changed or deleted.
--
-- "Stars" on the site always means Michelin stars: a fact about the restaurant (venues), not a member's
-- rating. venues.michelin_stars: 1, 2 or 3; null = none recorded. Set in the SQL Editor for now.
-- The feeds' existing "stars" column (always empty until now) carries it; reco_feed() and member_recos()
-- gain a michelin_stars column.

begin;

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

commit;

notify pgrst, 'reload schema';
