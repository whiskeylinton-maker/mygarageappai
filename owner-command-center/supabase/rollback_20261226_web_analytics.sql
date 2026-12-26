-- OPTIONAL full removal. Not needed to roll back the website (promote the previous deployment instead; these tables are harmless when unused).
-- Removes website traffic analytics completely (including its collected data). Nothing else depends on these objects.
drop function if exists public.owner_web_analytics(date, date, text);
drop function if exists public.owner_web_live();
drop function if exists public.web_track(jsonb);
drop table if exists public.web_stages, public.web_pageviews, public.web_sessions, public.web_visitors, public.web_rate;
