-- Removes website traffic analytics completely (including its collected data). Nothing else depends on these objects.
select cron.unschedule('web-analytics-prune');
drop function if exists public.owner_web_analytics(date, date, text);
drop function if exists public.owner_web_live();
drop function if exists public.web_track(jsonb);
drop function if exists public.web_analytics_prune();
drop table if exists public.web_stages, public.web_pageviews, public.web_sessions, public.web_visitors, public.web_rate;
