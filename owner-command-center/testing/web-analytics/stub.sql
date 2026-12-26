create role anon nologin; create role authenticated nologin; create role service_role nologin bypassrls; 
create schema auth; create schema cron; grant usage on schema public, auth to anon, authenticated, service_role;
create table cron.job(jobname text primary key, schedule text, command text);
create function cron.schedule(a text,b text,c text) returns bigint language sql as $$ insert into cron.job values(a,b,c); select 1::bigint $$;
create function cron.unschedule(a text) returns boolean language sql as $$ delete from cron.job where jobname=a; select true $$;
create table auth.users(id uuid primary key default gen_random_uuid(), email text, created_at timestamptz default now(), last_sign_in_at timestamptz);
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.sub', true),'')::uuid $$;
create table public.shops(id uuid primary key default gen_random_uuid(), name text, internal_account boolean default false, is_test_data boolean default false, subscription_status text, stripe_subscription_id text);
create table public.employees(user_id uuid, shop_id uuid, role text, active boolean default true);
create table public.stripe_events(id text primary key default gen_random_uuid()::text, type text, received_at timestamptz default now(), shop_id uuid, outcome text, before_state jsonb, after_state jsonb);
create table public.plan_consents(id uuid default gen_random_uuid(), created_at timestamptz default now(), shop_id uuid, user_id uuid, plan_key text);
create table public.user_presence(session_id uuid primary key, user_id uuid, last_seen_at timestamptz default now(), ended_at timestamptz);
alter table public.employees enable row level security;
create function public.is_platform_owner() returns boolean language sql stable security definer set search_path to '' as $$
 select auth.uid() = '3c368530-e2b6-41f8-a71b-4b928453649e'::uuid and exists (select 1 from public.employees e where e.user_id=auth.uid() and e.role='platform_owner' and e.active) $$;
