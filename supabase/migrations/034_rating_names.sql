-- 034: each club can rename its three main criteria (Plate, Bottles, Atmosphere).
-- Only the names change: the scores stay where they are (club_events.rating_food / rating_wine /
-- rating_vibe), so past dinners keep their figures under the new name. Nothing is deleted.
-- Safe to run more than once.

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

-- check: wons | {"wine": "Drinks"}
select slug, rating_labels from public.clubs order by id;
