-- 033: at The WONs, brigadiers vote on their own dinner too.
-- A club setting only (clubs.brigadiers_vote, added in 032); the same as the dashboard's
-- "Let brigadiers vote" link. Safe to run more than once.

update public.clubs set brigadiers_vote = true where slug = 'wons';

-- check: should show wons | true
select slug, brigadiers_vote from public.clubs order by id;
