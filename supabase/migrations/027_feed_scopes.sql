-- ===========================================================================
-- STEP 27: the home feed, flat, with four views (current club | Partners | All | Following)
-- ===========================================================================
--
-- Run once in the Supabase SQL Editor, after 026. Safe to run again. No table or data changes.
--
-- 1. club_partners(club): the clubs that partner with a club the caller belongs to (names), for the
--    feed's "Partners" option and its caption. Nothing for a club the caller is not a member of.
-- 2. activity_feed(): with a current club, "partner_clubs" = recos posted from the clubs that partner
--    with THAT club, at Partners or All visible level (never "My club"). Without a club: as before.
--    New column author_photo: the author's photo path, only when the viewer may see the original
--    (has_full_view: they share a club, the same rule as the full member card); null otherwise, and the
--    page shows initials. Partner-club members only ever get the blurred copy, so: initials.

begin;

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

notify pgrst, 'reload schema';

commit;
