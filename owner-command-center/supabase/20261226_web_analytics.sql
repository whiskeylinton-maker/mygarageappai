-- DriveMetrik website traffic analytics (first-party, owner-only).
-- ADDITIVE ONLY: five new tables, five new functions, one nightly cleanup job. Nothing existing is altered or dropped.
--
-- Writing:  only the site's own server (service_role) through web_track(). Browsers have no access to these tables.
-- Reading:  only owner_web_analytics() / owner_web_live(), which raise 42501 unless public.is_platform_owner()
--           (the pinned owner user id AND an active platform_owner role).
-- Privacy:  random visitor ids, no IP addresses, no names or emails, referrer host only (never the full address).
--           The rate limiter keys on a daily-rotating one-way hash that is deleted within a day.
-- "Started checkout" and "paying customer" are read from the existing plan_consents and stripe_events records,
-- so a browser can never claim them and no billing code is touched.

create table public.web_visitors (
  visitor_id      uuid primary key,
  first_seen_at   timestamptz not null default now(),
  last_seen_at    timestamptz not null default now(),
  persistent      boolean not null default true,       -- false = privacy mode: nothing stored in the browser, id lasts one page load
  user_id         uuid references auth.users(id) on delete set null,
  linked_at       timestamptz,
  existing_member boolean not null default false,      -- already had an account before this browser's first tracked visit
  is_owner        boolean not null default false       -- the platform owner's browser: excluded everywhere
);
create index web_visitors_user_idx on public.web_visitors (user_id) where user_id is not null;

create table public.web_sessions (
  session_id     uuid primary key,
  visitor_id     uuid not null references public.web_visitors(visitor_id) on delete cascade,
  started_at     timestamptz not null default now(),
  last_seen_at   timestamptz not null default now(),
  ended_at       timestamptz,
  is_new         boolean not null,                     -- this visitor's first ever session
  engaged        boolean not null default false,       -- clicked, typed, scrolled or touched
  active_seconds integer not null default 0,           -- time with the page actually on screen
  pageviews      integer not null default 0,
  entry_page     text,
  last_page      text,
  device         text,
  country        text,
  region         text,
  city           text,
  source         text not null default 'Direct',
  referrer_host  text,
  utm_source     text,
  utm_medium     text,
  utm_campaign   text,
  utm_term       text,
  utm_content    text
);
create index web_sessions_started_idx on public.web_sessions (started_at);
create index web_sessions_seen_idx    on public.web_sessions (last_seen_at desc);
create index web_sessions_visitor_idx on public.web_sessions (visitor_id, started_at);

create table public.web_pageviews (
  id         bigint generated always as identity primary key,
  session_id uuid not null references public.web_sessions(session_id) on delete cascade,
  visitor_id uuid not null references public.web_visitors(visitor_id) on delete cascade,
  page       text not null,
  viewed_at  timestamptz not null default now()
);
create index web_pageviews_viewed_idx  on public.web_pageviews (viewed_at);
create index web_pageviews_session_idx on public.web_pageviews (session_id);
create index web_pageviews_visitor_idx on public.web_pageviews (visitor_id);

-- one row per session and step, so repeats inside a session never count twice
create table public.web_stages (
  session_id uuid not null references public.web_sessions(session_id) on delete cascade,
  stage      text not null check (stage in ('pricing', 'signup_click', 'reg_start', 'reg_error', 'reg_complete')),
  visitor_id uuid not null references public.web_visitors(visitor_id) on delete cascade,
  at         timestamptz not null default now(),
  primary key (session_id, stage)
);
create index web_stages_visitor_idx on public.web_stages (visitor_id, at);

-- rate limiting and the daily "bots ignored" counter
create table public.web_rate (
  key  text not null,
  win  timestamptz not null,
  hits integer not null default 0,
  primary key (key, win)
);

alter table public.web_visitors  enable row level security;
alter table public.web_sessions  enable row level security;
alter table public.web_pageviews enable row level security;
alter table public.web_stages    enable row level security;
alter table public.web_rate      enable row level security;
revoke all on public.web_visitors, public.web_sessions, public.web_pageviews, public.web_stages, public.web_rate from public, anon, authenticated;

create or replace function public.web_track(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  k       text := p->>'kind';
  v_key   text := left(coalesce(p->>'rateKey', 'none'), 64);
  v_vis   uuid;
  v_ses   uuid;
  v_page  text;
  v_n     integer;
  v_new   boolean := false;
  vis     public.web_visitors;
  ses     public.web_sessions;
begin
  if k = 'bot' then
    insert into public.web_rate as r values ('bots', date_trunc('day', now() at time zone 'America/Chicago') at time zone 'America/Chicago', 1)
    on conflict (key, win) do update set hits = r.hits + 1;
    return jsonb_build_object('off', true);
  end if;
  if k not in ('view', 'beat', 'end', 'stage', 'link') then raise exception 'bad kind' using errcode = '22023'; end if;

  -- per connection: 90 events a minute and 900 an hour
  insert into public.web_rate as r values ('m:' || v_key, date_trunc('minute', now()), 1)
    on conflict (key, win) do update set hits = r.hits + 1 returning hits into v_n;
  if v_n > 90 then return jsonb_build_object('limited', true); end if;
  insert into public.web_rate as r values ('h:' || v_key, date_trunc('hour', now()), 1)
    on conflict (key, win) do update set hits = r.hits + 1 returning hits into v_n;
  if v_n > 900 then return jsonb_build_object('limited', true); end if;

  v_vis := (p->>'visitor')::uuid;
  v_ses := (p->>'session')::uuid;
  if v_vis is null or v_ses is null then raise exception 'bad id' using errcode = '22023'; end if;
  select * into vis from public.web_visitors where visitor_id = v_vis;
  if vis.is_owner then return jsonb_build_object('off', true); end if;

  if k = 'link' then            -- server-verified sign-in on this browser (user id comes from the checked login, never the browser)
    if vis.visitor_id is null then
      if coalesce((p->>'owner')::boolean, false) then return jsonb_build_object('off', true); end if;
      return jsonb_build_object('ok', true);
    end if;
    update public.web_visitors v set
      is_owner        = v.is_owner or coalesce((p->>'owner')::boolean, false),
      user_id         = coalesce(v.user_id, (p->>'user')::uuid),
      linked_at       = coalesce(v.linked_at, now()),
      existing_member = case when v.user_id is null
        then coalesce((select u.created_at < v.first_seen_at - interval '1 minute' from auth.users u where u.id = (p->>'user')::uuid), false)
        else v.existing_member end
    where v.visitor_id = v_vis;
    update public.web_sessions set ended_at = now() where session_id = v_ses and visitor_id = v_vis;
    return jsonb_build_object('ok', true, 'off', coalesce((p->>'owner')::boolean, false));
  end if;

  v_page := case when p->>'page' in ('home', 'features', 'pricing', 'forShops', 'forDrivers', 'about', 'roi', 'knowledgeBase', 'trial', 'login',
                                     'customer-app', 'contact', 'terms', 'privacy', 'refund') then p->>'page' else 'other' end;
  select * into ses from public.web_sessions where session_id = v_ses;
  if ses.session_id is not null and ses.visitor_id <> v_vis then raise exception 'bad id' using errcode = '22023'; end if;
  if ses.session_id is not null and k <> 'end' and ses.last_seen_at < now() - interval '30 minutes' then
    return jsonb_build_object('expired', true);          -- 30 minutes away = a new visit
  end if;

  if ses.session_id is null then
    if k <> 'view' then return jsonb_build_object('expired', true); end if;
    -- new visits: 30 an hour per connection, 3000 an hour in total
    insert into public.web_rate as r values ('n:' || v_key, date_trunc('hour', now()), 1)
      on conflict (key, win) do update set hits = r.hits + 1 returning hits into v_n;
    if v_n > 30 then return jsonb_build_object('limited', true); end if;
    insert into public.web_rate as r values ('new', date_trunc('hour', now()), 1)
      on conflict (key, win) do update set hits = r.hits + 1 returning hits into v_n;
    if v_n > 3000 then return jsonb_build_object('limited', true); end if;
    if vis.visitor_id is null then
      insert into public.web_visitors (visitor_id, persistent) values (v_vis, coalesce((p->>'persistent')::boolean, true)) on conflict do nothing;
      v_new := true;
    end if;
    insert into public.web_sessions (session_id, visitor_id, is_new, entry_page, last_page, device, country, region, city, source, referrer_host,
                                     utm_source, utm_medium, utm_campaign, utm_term, utm_content)
    values (v_ses, v_vis, v_new, v_page, v_page,
            case when p->>'device' in ('mobile', 'tablet', 'desktop') then p->>'device' else 'unknown' end,
            left(p->>'country', 2), left(p->>'region', 8), left(p->>'city', 80), left(coalesce(nullif(p->>'source', ''), 'Direct'), 40), left(p->>'referrer', 100),
            left(p->>'utm_source', 80), left(p->>'utm_medium', 80), left(p->>'utm_campaign', 80), left(p->>'utm_term', 80), left(p->>'utm_content', 80))
    on conflict do nothing;
  end if;

  update public.web_sessions s set
    active_seconds = s.active_seconds + case when s.ended_at is null and not coalesce((p->>'resume')::boolean, false)
                       then least(45, greatest(0, round(extract(epoch from now() - s.last_seen_at))::integer)) else 0 end,
    last_seen_at   = now(),
    ended_at       = case when k = 'end' then now() end,
    engaged        = s.engaged or coalesce((p->>'engaged')::boolean, false),
    last_page      = v_page,
    pageviews      = s.pageviews + case when k = 'view' and s.pageviews < 500 then 1 else 0 end
  where s.session_id = v_ses
  returning pageviews into v_n;
  update public.web_visitors set last_seen_at = now() where visitor_id = v_vis;

  if k = 'view' and v_n < 500 then
    insert into public.web_pageviews (session_id, visitor_id, page) values (v_ses, v_vis, v_page);
    if v_page in ('pricing', 'trial') then
      insert into public.web_stages (session_id, stage, visitor_id)
      values (v_ses, case v_page when 'pricing' then 'pricing' else 'signup_click' end, v_vis) on conflict do nothing;
    end if;
  elsif k = 'stage' and p->>'stage' in ('reg_start', 'reg_error', 'reg_complete') then
    insert into public.web_stages (session_id, stage, visitor_id) values (v_ses, p->>'stage', v_vis) on conflict do nothing;
  end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.owner_web_live()
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
begin
  if not public.is_platform_owner() then raise exception 'Not authorized' using errcode = '42501'; end if;
  return (
    with anon as (
      select s.* from public.web_sessions s join public.web_visitors v using (visitor_id)
      where s.ended_at is null and s.last_seen_at > now() - interval '90 seconds' and not v.is_owner
    ), mem as (          -- signed-in members come from the existing live-activity table; the owner is never counted
      select p.user_id from public.user_presence p
      where p.ended_at is null and p.last_seen_at > now() - interval '150 seconds'
        and not exists (select 1 from public.employees e where e.user_id = p.user_id and e.role = 'platform_owner')
      group by 1
    )
    select jsonb_build_object('serverNow', now(), 'expireSeconds', 90,
      'anonymous', (select count(distinct visitor_id) from anon),
      'members', (select count(*) from mem),
      'visitors', coalesce((select jsonb_agg(x) from (
        select jsonb_build_object('page', last_page, 'source', source, 'device', device, 'city', city, 'region', region, 'country', country,
                                  'startedAt', started_at, 'lastSeenAt', last_seen_at, 'views', pageviews, 'firstVisit', is_new) x
        from anon order by last_seen_at desc limit 25) q), '[]'::jsonb)));
end $$;

create or replace function public.owner_web_analytics(p_from date default null, p_to date default null, p_grain text default 'day')
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  tz    constant text := 'America/Chicago';
  today date := (now() at time zone 'America/Chicago')::date;
  d1    date := coalesce(p_from, (now() at time zone 'America/Chicago')::date - 29);
  d2    date := coalesce(p_to, (now() at time zone 'America/Chicago')::date);
  g     text := case when p_grain in ('day', 'week', 'month', 'year') then p_grain else 'day' end;
  t1    timestamptz; t2 timestamptz; t0 timestamptz;
begin
  if not public.is_platform_owner() then raise exception 'Not authorized' using errcode = '42501'; end if;
  if d2 > today then d2 := today; end if;
  if d1 > d2 then d1 := d2; end if;
  if d1 < d2 - 800 then d1 := d2 - 800; end if;
  t1 := d1::timestamp at time zone tz;
  t2 := (d2 + 1)::timestamp at time zone tz;
  t0 := (d1 - (d2 - d1 + 1))::timestamp at time zone tz;
  return (
    with hidden_users as (      -- owner, internal and test accounts never count as marketing traffic
      select e.user_id from public.employees e left join public.shops s on s.id = e.shop_id
      where e.role = 'platform_owner' or s.internal_account or s.is_test_data
    ), vis as materialized (
      select v.*, u.created_at as registered_at from public.web_visitors v left join auth.users u on u.id = v.user_id
      where not v.is_owner and not v.existing_member and (v.user_id is null or v.user_id not in (select user_id from hidden_users))
    ), ses as materialized (
      select s.* from public.web_sessions s join vis using (visitor_id) where s.started_at >= t1 and s.started_at < t2
    ), pv as materialized (
      select w.* from public.web_pageviews w join vis using (visitor_id) where w.viewed_at >= t1 and w.viewed_at < t2
    ), people as (
      select visitor_id, bool_or(not is_new) as came_back, bool_or(engaged) as engaged,
             (array_agg(source order by started_at))[1] as source,
             (array_agg(utm_source order by started_at))[1] as utm_source, (array_agg(utm_medium order by started_at))[1] as utm_medium,
             (array_agg(utm_campaign order by started_at))[1] as utm_campaign, (array_agg(utm_content order by started_at))[1] as utm_content,
             (array_agg(country order by started_at))[1] as country, (array_agg(region order by started_at))[1] as region, (array_agg(city order by started_at))[1] as city,
             (array_agg(device order by started_at))[1] as device
      from ses group by 1
    ), paid as (
      select e.user_id, min(x.received_at) as at from public.stripe_events x join public.employees e on e.shop_id = x.shop_id
      where x.outcome = 'applied' and x.after_state->>'status' = 'active' group by 1
    ), consent as (
      select user_id, min(created_at) as at from public.plan_consents group by 1
    ), st as (
      select w.visitor_id, w.stage, max(w.at) as last_at, min(w.at) as first_at from public.web_stages w join people using (visitor_id) group by 1, 2
    ), f as materialized (      -- one row per unique visitor in the range; later steps count whenever they happened, up to now
      select p.*, 
        exists (select 1 from st where st.visitor_id = p.visitor_id and stage = 'pricing'      and last_at >= t1) as s2,
        exists (select 1 from st where st.visitor_id = p.visitor_id and stage = 'signup_click' and last_at >= t1) as s3,
        exists (select 1 from st where st.visitor_id = p.visitor_id and stage = 'reg_start'    and last_at >= t1) as s4,
        exists (select 1 from st where st.visitor_id = p.visitor_id and stage = 'reg_error'    and last_at >= t1) as err,
        (exists (select 1 from st where st.visitor_id = p.visitor_id and stage = 'reg_complete' and last_at >= t1) or coalesce(v.registered_at >= t1, false)) as s5,
        coalesce(c.at >= t1, false) as s6, coalesce(pd.at >= t1, false) as s7,
        coalesce(least(v.registered_at, (select first_at from st where st.visitor_id = p.visitor_id and stage = 'reg_complete')) < t1, false) as already
      from people p join vis v using (visitor_id) left join consent c on c.user_id = v.user_id left join paid pd on pd.user_id = v.user_id
    ), fx as materialized (
      select *, case when s7 then 7 when s6 then 6 when s5 then 5 when s4 then 4 when s3 then 3 when s2 then 2 else 1 end as far from f where not already
    )
    select jsonb_build_object(
      'from', d1, 'to', d2, 'grain', g, 'timezone', tz, 'generatedAt', now(),
      'trackingSince', (select min(first_seen_at) from public.web_visitors),
      'summary', jsonb_build_object(
        'visitors', (select count(*) from people), 'sessions', (select count(*) from ses), 'pageviews', (select count(*) from pv),
        'avgSeconds', (select round(avg(active_seconds)) from ses),
        'returning', (select count(*) from people where came_back), 'firstTime', (select count(*) from people where not came_back),
        'engaged', (select count(*) from people where engaged),
        'privacyMode', (select count(*) from people join vis using (visitor_id) where not vis.persistent)),
      'previous', jsonb_build_object(
        'visitors', (select count(distinct s.visitor_id) from public.web_sessions s join vis using (visitor_id) where s.started_at >= t0 and s.started_at < t1),
        'pageviews', (select count(*) from public.web_pageviews w join vis using (visitor_id) where w.viewed_at >= t0 and w.viewed_at < t1)),
      'periods', (select jsonb_object_agg(k, jsonb_build_object(
          'visitors', (select count(distinct s.visitor_id) from public.web_sessions s join vis using (visitor_id) where s.started_at >= b),
          'pageviews', (select count(*) from public.web_pageviews w join vis using (visitor_id) where w.viewed_at >= b)))
        from (select k, date_trunc(k, today::timestamp) at time zone tz as b from unnest(array['day', 'week', 'month', 'year']) k) q),
      'series', (select coalesce(jsonb_agg(jsonb_build_object('d', b::date, 'firstTime', n - r, 'returning', r, 'pageviews', w) order by b), '[]'::jsonb) from (
        select b,
          (select count(distinct visitor_id) from ses where date_trunc(g, started_at at time zone tz) = b) as n,
          (select count(distinct visitor_id) from ses where date_trunc(g, started_at at time zone tz) = b and not is_new) as r,
          (select count(*) from pv where date_trunc(g, viewed_at at time zone tz) = b) as w
        from generate_series(date_trunc(g, d1::timestamp), d2::timestamp, ('1 ' || g)::interval) b) q),
      'pages', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (select jsonb_build_object('page', page, 'views', count(*), 'visitors', count(distinct visitor_id)) x
        from pv group by page order by count(*) desc, page) q),
      'devices', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (select jsonb_build_object('device', device, 'visitors', count(*)) x from people group by device order by count(*) desc) q),
      'locations', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (select jsonb_build_object('country', country, 'region', region, 'city', city, 'visitors', count(*)) x
        from people group by country, region, city order by count(*) desc, city limit 25) q),
      'sources', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (select jsonb_build_object('source', source, 'visitors', count(*), 'pricing', count(*) filter (where s2),
          'signup', count(*) filter (where s3), 'registered', count(*) filter (where s5), 'paying', count(*) filter (where s7)) x
        from fx group by source order by count(*) desc, source limit 25) q),
      'campaigns', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (select jsonb_build_object('source', utm_source, 'medium', utm_medium, 'campaign', utm_campaign, 'content', utm_content,
          'visitors', count(*), 'signup', count(*) filter (where s3), 'registered', count(*) filter (where s5), 'paying', count(*) filter (where s7)) x
        from fx where coalesce(utm_source, utm_medium, utm_campaign) is not null group by utm_source, utm_medium, utm_campaign, utm_content order by count(*) desc limit 25) q),
      -- did: unique visitors who did this exact step. reached: got at least this far. left: this was their last step.
      'funnel', (select jsonb_agg(jsonb_build_object('stage', stage, 'did', did, 'reached', (select count(*) from fx where far >= n), 'left', (select count(*) from fx where far = n)) order by n) from (
        select 1 n, 'visited' stage, (select count(*) from fx) did
        union all select 2, 'pricing', (select count(*) from fx where s2) union all select 3, 'signup_click', (select count(*) from fx where s3)
        union all select 4, 'reg_start', (select count(*) from fx where s4) union all select 5, 'reg_complete', (select count(*) from fx where s5)
        union all select 6, 'checkout', (select count(*) from fx where s6) union all select 7, 'paying', (select count(*) from fx where s7)) q),
      'signupErrors', (select count(*) from fx where err and not s5),
      'accountsCreated', (select count(*) from auth.users u where u.created_at >= t1 and u.created_at < t2 and u.id not in (select user_id from hidden_users)),
      'excluded', jsonb_build_object(
        'botHits', (select coalesce(sum(hits), 0) from public.web_rate where key = 'bots' and win >= t1 and win < t2),
        'ownerOrInternal', (select count(distinct s.visitor_id) from public.web_sessions s join public.web_visitors v using (visitor_id)
                            where s.started_at >= t1 and s.started_at < t2 and (v.is_owner or v.user_id in (select user_id from hidden_users))),
        'existingMembers', (select count(distinct s.visitor_id) from public.web_sessions s join public.web_visitors v using (visitor_id)
                            where s.started_at >= t1 and s.started_at < t2 and v.existing_member and not v.is_owner),
        'alreadyRegistered', (select count(*) from f where already))));
end $$;

create or replace function public.web_analytics_prune()
returns void
language sql
security definer
set search_path to ''
as $$
  delete from public.web_rate where key <> 'bots' and win < now() - interval '1 day';
  delete from public.web_rate where win < now() - interval '25 months';
  delete from public.web_sessions where started_at < now() - interval '25 months';
  delete from public.web_visitors v where v.last_seen_at < now() - interval '25 months';
$$;

revoke all on function public.web_track(jsonb) from public, anon, authenticated;
revoke all on function public.web_analytics_prune() from public, anon, authenticated;
revoke all on function public.owner_web_live() from public, anon;
revoke all on function public.owner_web_analytics(date, date, text) from public, anon;
grant execute on function public.web_track(jsonb) to service_role;
grant execute on function public.owner_web_live() to authenticated;
grant execute on function public.owner_web_analytics(date, date, text) to authenticated;

select cron.schedule('web-analytics-prune', '41 3 * * *', 'select public.web_analytics_prune()');
