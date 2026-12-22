-- 037: the members site moves from site.thenines.club to www.thenines.club.
-- Each club's stored address (used when switching clubs) follows. Run it right after the site has moved.
-- Safe to run more than once. Nothing is deleted.
update public.clubs
set site_url = replace(site_url, 'https://site.thenines.club/', 'https://www.thenines.club/')
where site_url like 'https://site.thenines.club/%';

select id, slug, site_url from public.clubs order by id;
