\set ON_ERROR_STOP 1
begin;
create temp table t(name text, pass boolean); grant all on t to public;
create function pg_temp.trk(k text, v int, s int, extra jsonb default '{}') returns jsonb language sql as $$ select public.web_track(jsonb_build_object('kind',k,'visitor',lpad(v::text,8,'0')||'-0000-4000-8000-000000000000','session',lpad(s::text,8,'0')||'-0000-4000-9000-000000000000','rateKey','k'||v,'page','home','source','Direct','device','mobile')||extra) $$;
create function pg_temp.rep() returns jsonb language sql as $$ select public.owner_web_analytics() $$;
insert into auth.users(id,email,created_at) values ('3c368530-e2b6-41f8-a71b-4b928453649e','owner@test',now()-interval '90 days'),('aaaaaaaa-0000-4000-8000-000000000001','new@test',now()+interval '1 second'),('aaaaaaaa-0000-4000-8000-000000000002','old@test',now()-interval '60 days'),('aaaaaaaa-0000-4000-8000-000000000003','tech@test',now()-interval '60 days') on conflict do nothing;
insert into profiles(id,email,display_name) select id,email,'T' from auth.users on conflict do nothing;
insert into shops(id,name,internal_account) values ('bbbbbbbb-0000-4000-8000-000000000001','New Shop',false),('bbbbbbbb-0000-4000-8000-000000000009','HQ',true) on conflict do nothing;
insert into employees(user_id,shop_id,role) values ('3c368530-e2b6-41f8-a71b-4b928453649e','bbbbbbbb-0000-4000-8000-000000000009','platform_owner'),('aaaaaaaa-0000-4000-8000-000000000001','bbbbbbbb-0000-4000-8000-000000000001','shop_owner'),('aaaaaaaa-0000-4000-8000-000000000003','bbbbbbbb-0000-4000-8000-000000000001','technician') on conflict do nothing;
-- v1: goes all the way. v2: home only, twice. v3: pricing, stops. v4: skips pricing, starts form. v5: owner. v6: existing member. 
select pg_temp.trk('view',1,1,'{"source":"Facebook","utm_source":"facebook","utm_campaign":"fall"}'), pg_temp.trk('view',1,1,'{"page":"pricing"}'), pg_temp.trk('view',1,1,'{"page":"pricing"}'), pg_temp.trk('view',1,1,'{"page":"trial"}'), pg_temp.trk('stage',1,1,'{"stage":"reg_start"}'), pg_temp.trk('stage',1,1,'{"stage":"reg_complete"}');
select pg_temp.trk('view',2,2), pg_temp.trk('view',2,3), pg_temp.trk('view',3,4,'{"page":"pricing","source":"TikTok"}'), pg_temp.trk('view',4,5,'{"page":"trial"}'), pg_temp.trk('stage',4,5,'{"stage":"reg_start"}'), pg_temp.trk('view',5,6), pg_temp.trk('view',6,7);
insert into t values ('browser cannot claim checkout or payment', pg_temp.trk('stage',3,4,'{"stage":"paying"}') is not null and not exists(select 1 from web_stages where stage not in ('pricing','signup_click','reg_start','reg_error','reg_complete')));
select pg_temp.trk('link',5,6,'{"user":"3c368530-e2b6-41f8-a71b-4b928453649e","owner":true}'), pg_temp.trk('link',6,7,'{"user":"aaaaaaaa-0000-4000-8000-000000000002"}'), pg_temp.trk('link',1,1,'{"user":"aaaaaaaa-0000-4000-8000-000000000001"}');
insert into t values ('owner browser is switched off for good', (pg_temp.trk('view',5,8)->>'off')::boolean);
insert into user_presence(session_id,user_id) values (gen_random_uuid(),'aaaaaaaa-0000-4000-8000-000000000001'),(gen_random_uuid(),'aaaaaaaa-0000-4000-8000-000000000001'),(gen_random_uuid(),'3c368530-e2b6-41f8-a71b-4b928453649e');
insert into plan_consents(user_id,shop_id,price_cents,terms_version,plan_key,created_at) values ('aaaaaaaa-0000-4000-8000-000000000001','bbbbbbbb-0000-4000-8000-000000000001',19900,'t','pro',now()+interval '2 s');
select set_config('request.jwt.sub','3c368530-e2b6-41f8-a71b-4b928453649e',true); set local role authenticated;
create temp view f as select x->>'stage' s,(x->>'did')::int did,(x->>'reached')::int reached,(x->>'left')::int lft from jsonb_array_elements(pg_temp.rep()->'funnel') x;
insert into t values ('unique visitors 4, visits 5, page views separate (8)', (select r->'summary'->>'visitors'='4' and r->'summary'->>'sessions'='5' and r->'summary'->>'pageviews'='8' from pg_temp.rep() r));
insert into t values ('repeat visitor counted as returning', (select r->'summary'->>'returning'='1' and r->'summary'->>'firstTime'='3' from pg_temp.rep() r));
insert into t values ('funnel: did = 4,2,2,2,1,1,0', (select array_agg(did order by array_position(array['visited','pricing','signup_click','reg_start','reg_complete','checkout','paying'],s))='{4,2,2,2,1,1,0}' from f));
insert into t values ('trial checkout is not counted as paying', (select did=0 from f where s='paying'));
insert into t values ('stopped-here adds up to all visitors', (select sum(lft)=4 from f));
insert into t values ('skipping pricing is not a loss at pricing', (select lft=1 from f where s='pricing'));
insert into t values ('owner and existing member excluded, and reported', (select r->'excluded'->>'ownerOrInternal'='1' and r->'excluded'->>'existingMembers'='1' from pg_temp.rep() r));
insert into t values ('live: 3 anonymous, 1 member (two tabs = one), owner not counted', (select l->>'anonymous'='3' and l->>'members'='1' from owner_web_live() l));
reset role;
insert into stripe_events(id,type,stripe_created,shop_id,outcome,after_state,received_at) values (gen_random_uuid()::text,'test',now(),'bbbbbbbb-0000-4000-8000-000000000001','applied','{"status":"trialing"}',now()+interval '3 s');
insert into t values ('Stripe trial start is not paying', (select did=0 from f where s='paying'));
insert into stripe_events(id,type,stripe_created,shop_id,outcome,after_state,received_at) values (gen_random_uuid()::text,'test',now(),'bbbbbbbb-0000-4000-8000-000000000001','applied','{"status":"active"}',now()+interval '4 s');
insert into t values ('Stripe active = paying, credited to Facebook / fall', (select did=1 from f where s='paying') and (select r->'campaigns'->0->>'campaign'='fall' and r->'campaigns'->0->>'paying'='1' from pg_temp.rep() r));
-- presence expiry, 30-minute rule
update web_sessions set last_seen_at=now()-interval '91 seconds' where session_id::text like '00000004%';
insert into t values ('visitor drops off after 90 seconds', owner_web_live()->>'anonymous'='2');
select pg_temp.trk('end',2,3); insert into t values ('closing the page drops them at once', (select ended_at is not null from web_sessions where session_id::text like '00000003%'));
update web_sessions set last_seen_at=now()-interval '31 minutes' where session_id::text like '00000005%';
insert into t values ('30 minutes away starts a new visit', (pg_temp.trk('beat',4,5)->>'expired')::boolean);
do $$ begin perform pg_temp.trk('beat',2,1); insert into t values ('another visitor''s visit cannot be hijacked', false); exception when others then insert into t values ('another visitor''s visit cannot be hijacked', true); end $$;
do $$ declare r jsonb; i int; begin for i in 1..100 loop r:=pg_temp.trk('beat',2,2); end loop; insert into t values ('rate limit: blocked after 90 a minute', (r->>'limited')::boolean); end $$;
do $$ declare r jsonb; i int; begin for i in 1..32 loop r:=pg_temp.trk('view',7,100+i); end loop; insert into t values ('rate limit: 30 new visits an hour per connection', (r->>'limited')::boolean and (select count(*)=30 from web_sessions where visitor_id::text like '00000007%')); end $$;
-- authorization
create function pg_temp.denied(q text) returns boolean language plpgsql as $$ begin execute q; return false; exception when insufficient_privilege then return true; end $$;
do $$ declare u text; q text; bad int:=0; n int:=0; begin
 foreach u in array array['aaaaaaaa-0000-4000-8000-000000000001','aaaaaaaa-0000-4000-8000-000000000003',''] loop
  perform set_config('request.jwt.sub',u,true);
  foreach q in array array['select public.owner_web_analytics()','select public.owner_web_live()','select 1 from public.web_visitors','select 1 from public.web_sessions','select 1 from public.web_pageviews','select 1 from public.web_stages','select 1 from public.web_rate','insert into public.web_rate values (''x'',now(),1)','select public.web_track(''{}''::jsonb)','select public.owner_dashboard()'] loop
   if u='' then set local role anon; else set local role authenticated; end if; n:=n+1; if not pg_temp.denied(q) then bad:=bad+1; raise notice 'ALLOWED % %',u,q; end if; reset role;
  end loop; end loop; insert into t values (n||' attempts by shop owner, technician and public all refused', bad=0); end $$;
select set_config('request.jwt.sub','3c368530-e2b6-41f8-a71b-4b928453649e',true); set local role authenticated;
insert into t values ('even the owner cannot touch the raw tables from a browser', pg_temp.denied('select 1 from public.web_sessions')); reset role;
insert into t select 'week, month and year charts work', bool_and(jsonb_array_length(owner_web_analytics(current_date-400,current_date,g)->'series')>=2) from unnest(array['week','month','year']) g;
insert into t select 'no column can hold an IP address, name or email', not exists(select 1 from information_schema.columns where table_schema='public' and table_name like 'web\_%' and column_name ~ '(^|_)(ip|email|name|phone|agent)');
select case when pass then 'PASS ' else 'FAIL ' end||name from t; 
rollback;
