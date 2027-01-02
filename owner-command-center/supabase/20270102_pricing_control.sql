-- DriveMetrik pricing control: who may change prices, a record of every price change, full line details on jobs and invoices, and employee PIN sessions that
-- the DATABASE enforces. Additive: new tables, new nullable columns, and seven existing functions replaced with versions that keep their old behavior and add checks.
-- Running this file changes no existing row: it has no DROP, TRUNCATE, or top-level DELETE or UPDATE. Undo with rollback_20270102_pricing_control.sql.

-- ---- 0. keep the exact text of the four functions this file replaces, so the rollback puts back exactly what was here -----------
create table public.pricing_function_backup (name text primary key, definition text not null, saved_at timestamptz not null default now());
alter table public.pricing_function_backup enable row level security; revoke all on public.pricing_function_backup from public, anon, authenticated;
insert into public.pricing_function_backup (name, definition) select f, pg_get_functiondef(f::regprocedure) from unnest(array['public.current_shop_role()','public.is_platform_owner()','public.dm_checkout_job(uuid,jsonb,numeric,boolean)','public.shop_records_save(jsonb)']) f;

-- ---- 1. employee PIN sessions ------------------------------------------------------------------------------------------
-- A PIN used to change only the screen: the server still saw the owner. Now the signed-in session itself is marked with the employee's role, so every rule
-- that asks current_shop_role() applies to the employee. A PIN can never give more than the account that is signed in.
create table public.staff_sessions (session_id uuid primary key, user_id uuid not null, shop_id uuid not null references public.shops(id) on delete cascade,
  employee_id text not null, employee_name text not null, title text not null, role public.shop_role not null, started_at timestamptz not null default now(), ended_at timestamptz);
create table public.staff_pin_tries (shop_id uuid not null references public.shops(id) on delete cascade, who text not null, fails int not null default 0, locked_until timestamptz, primary key (shop_id, who));
alter table public.staff_sessions enable row level security; alter table public.staff_pin_tries enable row level security;
revoke all on public.staff_sessions, public.staff_pin_tries from public, anon, authenticated;
create index staff_sessions_shop on public.staff_sessions (shop_id);

create function public.auth_session_id() returns uuid language sql stable set search_path to '' as $$ select nullif(auth.jwt()->>'session_id','')::uuid $$;
revoke all on function public.auth_session_id() from public, anon; grant execute on function public.auth_session_id() to authenticated;

create or replace function public.current_shop_role() returns public.shop_role language sql stable security definer set search_path to '' as $$
  select coalesce((select s.role from public.staff_sessions s where s.session_id = public.auth_session_id() and s.ended_at is null and s.user_id = e.user_id and s.shop_id = e.shop_id), e.role)
  from public.employees e where e.user_id = auth.uid() and e.active and e.shop_id is not null $$;

create function public.in_staff_session() returns boolean language sql stable security definer set search_path to '' as $$
  select exists (select 1 from public.staff_sessions s where s.session_id = public.auth_session_id() and s.ended_at is null and s.user_id = auth.uid()) $$;
revoke all on function public.in_staff_session() from public, anon; grant execute on function public.in_staff_session() to authenticated;

do $$ declare d text := pg_get_functiondef('public.is_platform_owner()'::regprocedure); n text; begin   -- same owner check as before, and never while an employee PIN is in use
  n := regexp_replace(d, '(select\s+)(auth\.uid\(\) = )', '\1not public.in_staff_session() and \2'); if n = d then raise exception 'is_platform_owner changed: review first'; end if; execute n; end $$;

create function public.staff_employee() returns text language sql stable security definer set search_path to '' as $$
  select s.employee_id from public.staff_sessions s where s.session_id = public.auth_session_id() and s.ended_at is null and s.user_id = auth.uid() $$;
revoke all on function public.staff_employee() from public, anon; grant execute on function public.staff_employee() to authenticated;

create function public.staff_list() returns jsonb language sql stable security definer set search_path to '' as $$   -- names only: no PIN, no pay
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', data->>'name', 'role', data->>'role', 'initials', data->>'initials', '_id', data->>'_id') order by data->>'name'), '[]')
  from public.shop_records where shop_id = public.current_shop_id() and kind = 'employees' and id <> 'managerPin' and archived_at is null and coalesce(data->>'active','true') <> 'false' $$;
revoke all on function public.staff_list() from public, anon; grant execute on function public.staff_list() to authenticated;

create function public.staff_pin_wait(p_shop uuid, p_who text) returns int language sql stable security definer set search_path to '' as $$
  select greatest(0, ceil(extract(epoch from locked_until - now())))::int from public.staff_pin_tries where shop_id = p_shop and who = p_who and locked_until > now() $$;
create function public.staff_pin_bad(p_shop uuid, p_who text) returns jsonb language plpgsql security definer set search_path to '' as $$
declare f int; begin
  insert into public.staff_pin_tries as t (shop_id, who, fails) values (p_shop, p_who, 1) on conflict (shop_id, who) do update set fails = case when t.locked_until < now() then 1 else t.fails + 1 end, locked_until = case when t.locked_until < now() then null else t.locked_until end returning fails into f;
  if f >= 5 then update public.staff_pin_tries set locked_until = now() + interval '5 minutes', fails = 0 where shop_id = p_shop and who = p_who; return jsonb_build_object('ok', false, 'error', 'Too many wrong tries. Locked for 5 minutes.'); end if;
  return jsonb_build_object('ok', false, 'error', 'Incorrect PIN. ' || (5 - f) || ' tries left.'); end $$;
revoke all on function public.staff_pin_wait(uuid, text), public.staff_pin_bad(uuid, text) from public, anon, authenticated;

create function public.staff_start(p_employee text, p_pin text) returns jsonb language plpgsql security definer set search_path to '' as $$
declare s uuid := public.current_shop_id(); sid uuid := public.auth_session_id(); acct text; e public.shop_records; n int; w text; r text; t text; begin
  if s is null or sid is null then raise exception 'Not permitted' using errcode = '42501'; end if;
  select role::text into acct from public.employees where user_id = auth.uid() and shop_id = s and active;
  w := coalesce('e:' || p_employee, 's:' || sid); if public.staff_pin_wait(s, w) > 0 then return jsonb_build_object('ok', false, 'error', 'Too many wrong tries. Try again in ' || public.staff_pin_wait(s, w) || ' seconds.'); end if;
  if p_pin !~ '^\d{4,8}$' then return jsonb_build_object('ok', false, 'error', 'Enter your PIN.'); end if;
  select count(*) into n from public.shop_records where shop_id = s and kind = 'employees' and id <> 'managerPin' and archived_at is null and coalesce(data->>'active','true') <> 'false' and data->>'pin' = p_pin and (p_employee is null or id = p_employee);
  if n > 1 then return jsonb_build_object('ok', false, 'error', 'Two people share that PIN. Choose your name first.'); end if;
  if n = 0 then return public.staff_pin_bad(s, w); end if;
  select * into e from public.shop_records where shop_id = s and kind = 'employees' and id <> 'managerPin' and archived_at is null and coalesce(data->>'active','true') <> 'false' and data->>'pin' = p_pin and (p_employee is null or id = p_employee);
  update public.staff_pin_tries set fails = 0, locked_until = null where shop_id = s and who = w; t := coalesce(nullif(e.data->>'role',''), 'Technician');
  r := case t when 'Shop Owner' then 'shop_owner' when 'General Manager' then 'manager' when 'Service Advisor' then 'service_advisor' when 'Fleet Manager' then 'service_advisor' when 'Shop Foreman' then 'service_advisor' when 'Cashier' then 'cashier' when 'Accountant' then 'accountant' else 'technician' end;
  if acct = 'manager' and r = 'shop_owner' then r := 'manager'; elsif acct not in ('shop_owner','platform_owner','manager') then r := acct; end if;
  insert into public.staff_sessions (session_id, user_id, shop_id, employee_id, employee_name, title, role) values (sid, auth.uid(), s, e.id, left(coalesce(e.data->>'name','Staff'),80), left(t,40), r::public.shop_role)
    on conflict (session_id) do update set user_id = excluded.user_id, shop_id = excluded.shop_id, employee_id = excluded.employee_id, employee_name = excluded.employee_name, title = excluded.title, role = excluded.role, started_at = now(), ended_at = null;
  return jsonb_build_object('ok', true, 'id', e.id, 'name', e.data->>'name', 'title', t, 'role', r, 'initials', e.data->>'initials'); end $$;
revoke all on function public.staff_start(text, text) from public, anon; grant execute on function public.staff_start(text, text) to authenticated;

create function public.staff_end(p_pin text) returns jsonb language plpgsql security definer set search_path to '' as $$   -- back to the signed-in account: needs the owner PIN that account set
declare s uuid := public.current_shop_id(); w text := 'owner'; k text; begin
  if s is null or public.auth_session_id() is null then raise exception 'Not permitted' using errcode = '42501'; end if; if not public.in_staff_session() then return jsonb_build_object('ok', true); end if;
  select data->>'pin' into k from public.shop_records where shop_id = s and kind = 'employees' and id = 'managerPin' and archived_at is null;
  if k is null or k = '0000' then return jsonb_build_object('ok', false, 'error', 'No owner PIN is set. Sign out, then sign in with the owner email and password.'); end if;
  if public.staff_pin_wait(s, w) > 0 then return jsonb_build_object('ok', false, 'error', 'Too many wrong tries. Try again in ' || public.staff_pin_wait(s, w) || ' seconds.'); end if;
  if k is distinct from p_pin then return public.staff_pin_bad(s, w); end if;
  update public.staff_pin_tries set fails = 0, locked_until = null where shop_id = s and who = w; update public.staff_sessions set ended_at = now() where session_id = public.auth_session_id(); return jsonb_build_object('ok', true); end $$;
revoke all on function public.staff_end(text) from public, anon; grant execute on function public.staff_end(text) to authenticated;

-- ---- 2. permissions ------------------------------------------------------------------------------------------------------
create function public.shop_perm_default(r text, p text) returns boolean language sql immutable set search_path to '' as $$
  select case when r in ('shop_owner','platform_owner') then true when r = 'manager' then true when r = 'service_advisor' then p in ('job_price','discount','view_cost') when r = 'cashier' then p = 'discount'
    when r = 'accountant' then p in ('view_cost','view_profit') else false end $$;
create function public.shop_can(p text) returns boolean language sql stable security definer set search_path to '' as $$
  select case when p not in ('job_price','default_price','labor_rate','packages','view_cost','view_profit','discount','refund','void') or r is null then false when r in ('shop_owner','platform_owner') then true
    when p in ('refund','void') and r <> 'manager' then false
    else coalesce((select (data->'v'->r->>p)::boolean from public.shop_records where shop_id = public.current_shop_id() and kind = 'settings' and id = 'permissions' and archived_at is null), public.shop_perm_default(r, p)) end
  from (select public.current_shop_role()::text r) x $$;
create function public.shop_my_perms() returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_object_agg(p, public.shop_can(p)) from unnest(array['job_price','default_price','labor_rate','packages','view_cost','view_profit','discount','refund','void']) p $$;
revoke all on function public.shop_perm_default(text, text), public.shop_can(text), public.shop_my_perms() from public, anon; grant execute on function public.shop_perm_default(text, text), public.shop_can(text), public.shop_my_perms() to authenticated;

-- ---- 3. price history ----------------------------------------------------------------------------------------------------
create table public.price_changes (id bigint generated always as identity primary key, shop_id uuid not null references public.shops(id) on delete cascade, at timestamptz not null default now(), user_id uuid, employee text not null, role text,
  scope text not null check (scope in ('default','inventory','rates','permission','job','invoice','estimate')), target text not null, label text not null, field text not null, old_value text, new_value text, reason text);
create index price_changes_shop on public.price_changes (shop_id, at desc); alter table public.price_changes enable row level security;
revoke all on public.price_changes from public, anon, authenticated; grant select on public.price_changes to authenticated;
create policy own_shop_read on public.price_changes for select to authenticated using (shop_id = (select public.current_shop_id()) and (select public.shop_can('default_price')));
create function public.price_log(p_shop uuid, p_scope text, p_target text, p_label text, p_field text, p_old text, p_new text, p_reason text default null) returns void language sql security definer set search_path to '' as $$
  insert into public.price_changes (shop_id, user_id, employee, role, scope, target, label, field, old_value, new_value, reason)
  select p_shop, auth.uid(), coalesce((select employee_name from public.staff_sessions where session_id = public.auth_session_id() and ended_at is null and user_id = auth.uid()), (select nullif(btrim(display_name),'') from public.profiles where id = auth.uid()), 'Account owner'), public.current_shop_role()::text, p_scope, left(p_target,80), left(coalesce(p_label,''),160), p_field, left(p_old,80), left(p_new,80), nullif(left(btrim(p_reason),200),'') $$;
revoke all on function public.price_log(uuid, text, text, text, text, text, text, text) from public, anon, authenticated;

-- Saved price list, labor rates and permissions: every changed number is recorded, and package changes need the package permission.
create function public.price_settings_audit() returns trigger language plpgsql security definer set search_path to '' as $$
declare a jsonb; b jsonb; o jsonb; x jsonb; f text; k text; begin
  if new.kind = 'estimates' then
    if tg_op = 'UPDATE' and new.data->'lineItems' is distinct from old.data->'lineItems' then
      for x in select jsonb_array_elements(new.data->'lineItems') loop
        select v into o from jsonb_array_elements(old.data->'lineItems') v where v->>'label' = x->>'label' limit 1;
        if o is not null and round((o->>'price')::numeric / greatest(coalesce((o->>'qty')::numeric,1),0.01), 2) is distinct from round((x->>'price')::numeric / greatest(coalesce((x->>'qty')::numeric,1),0.01), 2) and coalesce(o->>'hours','') = coalesce(x->>'hours','') then
          if auth.uid() is not null and not public.shop_can('job_price') then raise exception 'Your role cannot change prices. Ask a manager.' using errcode = '42501'; end if;
          perform public.price_log(new.shop_id, 'estimate', new.id, x->>'label', 'price', o->>'price', x->>'price', x->>'reason'); end if; end loop; end if; return new; end if;
  if new.kind <> 'settings' or new.id not in ('serviceCatalog','pricing','permissions') then return new; end if;
  b := new.data->'v'; a := case when tg_op = 'UPDATE' then old.data->'v' end; if a is not distinct from b then return new; end if;
  if new.id = 'permissions' then
    for k in select jsonb_object_keys(b) loop for f in select jsonb_object_keys(b->k) loop if a->k->>f is distinct from b->k->>f then perform public.price_log(new.shop_id, 'permission', k, k, f, a->k->>f, b->k->>f); end if; end loop; end loop; return new; end if;
  if new.id = 'pricing' then
    for x in select jsonb_array_elements(coalesce(b->'rates','[]')) loop select v into o from jsonb_array_elements(coalesce(a->'rates','[]')) v where v->>'id' = x->>'id' limit 1;
      if o->>'rate' is distinct from x->>'rate' then perform public.price_log(new.shop_id, 'rates', x->>'id', x->>'name', 'rate', o->>'rate', x->>'rate'); end if; end loop;
    foreach f in array array['minLabor','laborTiers','markup','matrix','supplies'] loop if a->f is distinct from b->f then perform public.price_log(new.shop_id, 'rates', f, f, f, a->>f, b->>f); end if; end loop; return new; end if;
  if jsonb_typeof(b) is distinct from 'array' then raise exception 'Invalid record.' using errcode = '22023'; end if;
  for x, o in select n.v, p.v from jsonb_array_elements(b) n(v) full join jsonb_array_elements(coalesce(a,'[]')) p(v) on n.v->>'id' = p.v->>'id' where n.v is distinct from p.v loop
    if tg_op = 'UPDATE' and auth.uid() is not null and not public.shop_can(case when coalesce(x->>'type', o->>'type', '') = 'package' then 'packages' else 'default_price' end) then raise exception 'Your role cannot change saved prices.' using errcode = '42501'; end if;
    if a is null then continue; end if;
    if x is null then perform public.price_log(new.shop_id, 'default', o->>'id', o->>'name', 'removed', coalesce(o->>'basePrice', o->>'partsPrice'), null); continue; end if;
    if o is null then perform public.price_log(new.shop_id, 'default', x->>'id', x->>'name', 'added', null, coalesce(x->>'basePrice', x->>'partsPrice')); continue; end if;
    foreach f in array array['name','basePrice','partsPrice','partsCost','laborHours','laborRate','rateId','includedQty','overagePrice','syntheticUpcharge','filterSurcharge','active'] loop
      if o->>f is distinct from x->>f and not (f = 'active' and coalesce(o->>f,'true') = coalesce(x->>f,'true')) then perform public.price_log(new.shop_id, 'default', x->>'id', x->>'name', f, o->>f, x->>f); end if; end loop; end loop;
  return new; end $$;
revoke all on function public.price_settings_audit() from public, anon, authenticated;
create trigger price_settings_audit after insert or update on public.shop_records for each row when (new.kind in ('settings','estimates')) execute function public.price_settings_audit();

-- Inventory price and cost.
create function public.price_inventory_audit() returns trigger language plpgsql security definer set search_path to '' as $$ begin
  if tg_op = 'INSERT' then if auth.uid() is not null and not public.shop_can('default_price') then raise exception 'Your role cannot add items.' using errcode = '42501'; end if; return new; end if;
  if new.sell_price is distinct from old.sell_price or new.cost is distinct from old.cost then
    if auth.uid() is not null and not public.shop_can('default_price') then raise exception 'Your role cannot change saved prices.' using errcode = '42501'; end if;
    if new.sell_price is distinct from old.sell_price then perform public.price_log(new.shop_id, 'inventory', new.id::text, new.name, 'price', old.sell_price::text, new.sell_price::text); end if;
    if new.cost is distinct from old.cost then perform public.price_log(new.shop_id, 'inventory', new.id::text, new.name, 'cost', old.cost::text, new.cost::text); end if; end if; return new; end $$;
revoke all on function public.price_inventory_audit() from public, anon, authenticated;
create trigger price_inventory_audit before insert or update on public.inventory_items for each row execute function public.price_inventory_audit();
create function public.inventory_costs() returns jsonb language sql stable security definer set search_path to '' as $$
  select case when public.shop_can('view_cost') then (select coalesce(jsonb_object_agg(id, cost),'{}') from public.inventory_items where shop_id = public.current_shop_id() and archived_at is null and cost is not null) else '{}'::jsonb end $$;
revoke all on function public.inventory_costs() from public, anon; grant execute on function public.inventory_costs() to authenticated;

-- Quick Sell: below the list price needs the price permission; a discount without a coupon needs the discount permission; refunds and voids can be switched off for managers.
create function public.price_retail_check() returns trigger language plpgsql security definer set search_path to '' as $$ begin
  if auth.uid() is null then return new; end if;
  if tg_table_name = 'retail_sale_lines' then if new.list_price_cents is not null and new.unit_price_cents < new.list_price_cents and not public.shop_can('job_price') then raise exception 'Your role cannot lower prices. Ask a manager.' using errcode = '42501'; end if;
  elsif tg_table_name = 'retail_sales' then if new.discount_cents > 0 and new.coupon_code is null and not public.shop_can('discount') then raise exception 'Your role cannot give discounts.' using errcode = '42501'; end if;
  elsif tg_table_name = 'retail_refunds' then if not public.shop_can(case when new.kind = 'void' then 'void' else 'refund' end) then raise exception 'Your role cannot do this.' using errcode = '42501'; end if; end if; return new; end $$;
revoke all on function public.price_retail_check() from public, anon, authenticated;
create trigger price_retail_check before insert on public.retail_sale_lines for each row execute function public.price_retail_check();
create trigger price_retail_check before insert on public.retail_sales for each row execute function public.price_retail_check();
create trigger price_retail_check before insert on public.retail_refunds for each row execute function public.price_retail_check();

-- ---- 4. job and invoice lines keep everything: quantity, unit price, hours, rate, discount, part number ------------------------
alter table public.job_line_items add column if not exists detail jsonb, add column if not exists position int;
alter table public.invoice_line_items add column if not exists detail jsonb, add column if not exists position int;
alter table public.jobs add column if not exists items_rev int not null default 0;
create table public.job_line_costs (line_id uuid primary key references public.job_line_items(id) on delete cascade, shop_id uuid not null, cost numeric(12,2) check (cost >= 0));
-- Every changed or removed line is copied here first, whichever code changed it, so an edit never destroys the earlier version.
create table public.line_history (id bigint generated always as identity primary key, at timestamptz not null default now(), shop_id uuid not null references public.shops(id) on delete cascade, by_user uuid, source text not null, parent_id uuid not null, line_id uuid not null, action text not null, was jsonb not null);
create index line_history_shop on public.line_history (shop_id, parent_id, at); alter table public.line_history enable row level security;
revoke all on public.line_history from public, anon, authenticated; grant select on public.line_history to authenticated;
create policy own_shop_read on public.line_history for select to authenticated using (shop_id = (select public.current_shop_id()) and (select public.shop_can('default_price')) and (select public.shop_can('view_cost')));
create function public.line_keep_history() returns trigger language plpgsql security definer set search_path to '' as $$ declare s uuid; w jsonb := to_jsonb(old); p uuid; begin
  if tg_op = 'UPDATE' and to_jsonb(new) = w then return new; end if;
  if tg_table_name = 'job_line_items' then p := (w->>'job_id')::uuid; select shop_id into s from public.jobs where id = p; w := w || jsonb_build_object('cost', (select cost from public.job_line_costs where line_id = old.id));
  else p := (w->>'invoice_id')::uuid; select shop_id into s from public.invoices where id = p; end if;
  if s is not null then insert into public.line_history (shop_id, by_user, source, parent_id, line_id, action, was) values (s, auth.uid(), case tg_table_name when 'job_line_items' then 'job' else 'invoice' end, p, old.id, case tg_op when 'DELETE' then 'removed' else 'changed' end, w); end if;
  return case tg_op when 'DELETE' then old else new end; end $$;
revoke all on function public.line_keep_history() from public, anon, authenticated;
create trigger line_keep_history before update or delete on public.job_line_items for each row execute function public.line_keep_history();
create trigger line_keep_history before update or delete on public.invoice_line_items for each row execute function public.line_keep_history();
create table public.invoice_costs (invoice_id uuid primary key references public.invoices(id) on delete cascade, shop_id uuid not null, lines jsonb not null, total numeric(12,2) not null, unknown int not null default 0, at timestamptz not null default now());
alter table public.job_line_costs enable row level security; alter table public.invoice_costs enable row level security;
revoke all on public.job_line_costs, public.invoice_costs from public, anon, authenticated; grant select on public.job_line_costs, public.invoice_costs to authenticated;
create policy own_shop_read on public.job_line_costs for select to authenticated using (shop_id = (select public.current_shop_id()) and (select public.shop_can('view_cost')));
create policy own_shop_read on public.invoice_costs for select to authenticated using (shop_id = (select public.current_shop_id()) and (select public.shop_can('view_cost')));
create index job_line_costs_shop on public.job_line_costs (shop_id); create index invoice_costs_shop on public.invoice_costs (shop_id);

-- Checks new lines against the old ones and the saved price list. The price must equal quantity x unit price (or hours x rate) less the line discount, to the cent.
create function public.price_lines(p_shop uuid, p_scope text, p_target text, p_new jsonb, p_old jsonb) returns jsonb language plpgsql security definer set search_path to '' as $$
declare x jsonb; o jsonb; c jsonb; d jsonb; r jsonb := '[]'; lbl text; kd text; pr numeric; q numeric; un numeric; hr numeric; rt numeric; dc numeric; oq numeric; ou numeric; lst numeric; cst numeric; used int[] := '{}'; i int; n int := 0; can boolean := auth.uid() is null or public.shop_can('job_price'); cat jsonb; std numeric; inv public.inventory_items; begin
  if jsonb_typeof(p_new) is distinct from 'array' or jsonb_array_length(p_new) > 200 then raise exception 'Invalid line items' using errcode = '22023'; end if;
  select data->'v' into cat from public.shop_records where shop_id = p_shop and kind = 'settings' and id = 'serviceCatalog' and archived_at is null;
  select (v->>'rate')::numeric into std from public.shop_records s, jsonb_array_elements(s.data->'v'->'rates') v where s.shop_id = p_shop and s.kind = 'settings' and s.id = 'pricing' and s.archived_at is null and v->>'id' = 'standard' limit 1;
  for x in select jsonb_array_elements(p_new) loop n := n + 1; lbl := left(btrim(regexp_replace(coalesce(x->>'label',''), '[[:cntrl:]]+', ' ', 'g')),120); kd := case when x->>'kind' ~ '^[a-z_]{1,20}$' then x->>'kind' else 'service' end; pr := round(coalesce((x->>'price')::numeric,0),2); d := coalesce(x->'detail','{}');
    if lbl = '' or pr < 0 or pr > 100000 then raise exception 'Check the name and price on line %.', n using errcode = '22023'; end if;
    q := (d->>'qty')::numeric; un := (d->>'unit')::numeric; hr := (d->>'hours')::numeric; rt := (d->>'rate')::numeric; dc := coalesce((d->>'discount')::numeric,0);
    if q <= 0 or q > 9999 or un < 0 or un > 100000 or hr < 0 or hr > 1000 or rt < 0 or rt > 10000 or dc < 0 then raise exception 'Check the quantity, hours and price on line %.', n using errcode = '22023'; end if;
    if kd = 'labor' and hr is not null and rt is not null and abs(round(hr*rt,2) - dc - pr) > 0.011 or kd <> 'labor' and q is not null and un is not null and abs(round(q*un,2) - dc - pr) > 0.011 then raise exception 'The price on line % does not add up. Open it and save it again.', n using errcode = '22023'; end if;
    o := null; for i in 0..coalesce(jsonb_array_length(p_old),0)-1 loop if not i = any (used) and p_old->i->>'label' = lbl and p_old->i->>'kind' = kd then o := p_old->i; used := used || i; exit; end if; end loop;
    if o is null and n <= coalesce(jsonb_array_length(p_old),0) and jsonb_array_length(p_old) = jsonb_array_length(p_new) and not (n-1) = any (used) and can then o := p_old->(n-1); used := used || (n-1); end if;   -- renamed line
    un := case when kd = 'labor' and coalesce(hr,0) > 0 then (pr+dc)/hr else (pr+dc)/coalesce(q,1) end;
    if o is not null then oq := case when kd = 'labor' and coalesce((o->'detail'->>'hours')::numeric,0) > 0 then (o->'detail'->>'hours')::numeric else coalesce((o->'detail'->>'qty')::numeric,1) end; ou := ((o->>'price')::numeric + coalesce((o->'detail'->>'discount')::numeric,0)) / oq; end if;
    lst := null; cst := null; inv := null; c := null;
    if d->'ref'->>'t' = 'inv' and d->'ref'->>'id' ~ '^[0-9a-f-]{36}$' then select * into inv from public.inventory_items where id = (d->'ref'->>'id')::uuid and shop_id = p_shop; lst := inv.sell_price; cst := inv.cost * coalesce(q,1); end if;
    if d->'ref'->>'t' = 'svc' then select v into c from jsonb_array_elements(coalesce(cat,'[]')) v where v->>'id' = d->'ref'->>'id' limit 1; if c is not null then lst := case when kd = 'labor' then coalesce((c->>'laborRate')::numeric, std, 0) else coalesce((c->>'basePrice')::numeric, (c->>'partsPrice')::numeric, 0) end; cst := (c->>'partsCost')::numeric * case when kd = 'labor' then null else coalesce(q,1) end; end if; end if;
    if not can then
      if o is not null and abs(un - ou) <= 0.02 then null; elsif lst is not null and un >= lst - 0.02 then null; else raise exception 'Your role cannot set the price of "%". Ask a manager.', lbl using errcode = '42501'; end if; end if;
    if dc > coalesce((o->'detail'->>'discount')::numeric,0) and auth.uid() is not null and not public.shop_can('discount') then raise exception 'Your role cannot give discounts.' using errcode = '42501'; end if;
    if x ? 'cost' and jsonb_typeof(x->'cost') = 'number' and (auth.uid() is null or public.shop_can('view_cost')) then cst := (x->>'cost')::numeric; elsif o->>'cost' is not null then cst := round((o->>'cost')::numeric / coalesce((o->'detail'->>'qty')::numeric,1) * coalesce(q,1), 2); end if;
    if kd = 'labor' then cst := null; end if; if cst < 0 or cst > 100000 then raise exception 'Check the cost on line %.', n using errcode = '22023'; end if;
    if o is not null and abs(un - ou) > 0.005 and p_scope is not null then perform public.price_log(p_shop, p_scope, p_target, lbl, case when kd = 'labor' and hr is not null then 'rate' else 'unit price' end, round(ou,2)::text, round(un,2)::text, d->>'reason');
    elsif o is null and lst is not null and lst > 0 and abs(un - lst) > 0.005 and p_scope is not null then perform public.price_log(p_shop, p_scope, p_target, lbl, 'different from price list', round(lst,2)::text, round(un,2)::text, d->>'reason'); end if;
    if o is not null and dc <> coalesce((o->'detail'->>'discount')::numeric,0) and p_scope is not null then perform public.price_log(p_shop, p_scope, p_target, lbl, 'discount', coalesce(o->'detail'->>'discount','0'), dc::text, d->>'reason'); end if;
    r := r || jsonb_build_object('label', lbl, 'kind', kd, 'price', pr, 'cost', round(cst,2), 'detail', jsonb_strip_nulls(jsonb_build_object('qty', q, 'unit', d->'unit', 'hours', hr, 'rate', rt, 'discount', nullif(dc,0), 'partNumber', left(d->>'partNumber',60), 'estHours', (d->>'estHours')::numeric, 'ref', case when jsonb_typeof(d->'ref') = 'object' then jsonb_build_object('t', left(d->'ref'->>'t',4), 'id', left(d->'ref'->>'id',80)) end)));
  end loop; return r; end $$;
revoke all on function public.price_lines(uuid, text, text, jsonb, jsonb) from public, anon, authenticated;

create function public.job_items_save(p_job uuid, p_items jsonb, p_rev int default null) returns jsonb language plpgsql security definer set search_path to '' as $$
declare s uuid := public.current_shop_id(); j public.jobs; o jsonb; n jsonb; x jsonb; i int := 0; l uuid; ids uuid[]; begin
  if auth.uid() is null or s is null or public.current_shop_role()::text in ('accountant','customer') then raise exception 'Not permitted' using errcode = '42501'; end if;
  if not public.shop_can_write() then raise exception 'This account is read-only until a plan is active.' using errcode = '42501'; end if;
  select * into j from public.jobs where id = p_job and shop_id = s for update; if not found then raise exception 'Job not found' using errcode = 'P0002'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('label', k.label, 'kind', k.kind, 'price', k.price, 'detail', coalesce(k.detail,'{}'), 'cost', c.cost) order by k.position nulls last, k.id),'[]') into o from public.job_line_items k left join public.job_line_costs c on c.line_id = k.id where k.job_id = p_job;
  if exists (select 1 from public.invoices where shop_id = s and job_id = p_job and lower(status) in ('paid','refunded')) then
    if (select jsonb_agg(jsonb_build_array(v->>'label', round((v->>'price')::numeric,2)) order by v->>'label', (v->>'price')::numeric) from jsonb_array_elements(p_items) v) is distinct from (select jsonb_agg(jsonb_build_array(v->>'label', round((v->>'price')::numeric,2)) order by v->>'label', (v->>'price')::numeric) from jsonb_array_elements(o) v)
      then raise exception 'This job is paid, so its prices are locked. Use a refund for corrections.' using errcode = '23514'; end if; return jsonb_build_object('rev', j.items_rev, 'items', o); end if;
  if p_rev is not null and p_rev <> j.items_rev then raise exception 'Someone else changed this job first.' using errcode = '40001'; end if;
  n := public.price_lines(s, 'job', coalesce(j.job_number, p_job::text), p_items, o);
  select coalesce(array_agg(id order by position nulls last, id),'{}') into ids from public.job_line_items where job_id = p_job;
  for x in select jsonb_array_elements(n) loop i := i + 1; l := ids[i];   -- lines are changed in place
    if l is null then insert into public.job_line_items (job_id, label, kind, price, detail, position) values (p_job, x->>'label', x->>'kind', (x->>'price')::numeric, x->'detail', i) returning id into l;
    else update public.job_line_items set label = x->>'label', kind = x->>'kind', price = (x->>'price')::numeric, detail = x->'detail', position = i where id = l; end if;
    insert into public.job_line_costs (line_id, shop_id, cost) values (l, s, (x->>'cost')::numeric) on conflict (line_id) do update set cost = excluded.cost; end loop;
  delete from public.job_line_items where job_id = p_job and id = any (ids[i+1:]);   -- only lines the employee took off the job; line_history keeps them
  if n is distinct from o then update public.jobs set items_rev = items_rev + 1 where id = p_job returning * into j; end if;
  return jsonb_build_object('rev', j.items_rev, 'items', n); end $$;
revoke all on function public.job_items_save(uuid, jsonb, int) from public, anon; grant execute on function public.job_items_save(uuid, jsonb, int) to authenticated;
create function public.job_costs() returns jsonb language sql stable security definer set search_path to '' as $$
  select case when public.shop_can('view_cost') then (select coalesce(jsonb_object_agg(line_id, cost),'{}') from public.job_line_costs where shop_id = public.current_shop_id() and cost is not null) else '{}'::jsonb end $$;
revoke all on function public.job_costs() from public, anon; grant execute on function public.job_costs() to authenticated;

-- An unpaid invoice can follow a changed job. Paid, refunded, void or part-paid invoices never change.
create function public.invoice_open(p_invoice uuid, p_shop uuid) returns public.invoices language plpgsql security definer set search_path to '' as $$
declare v public.invoices; begin select * into v from public.invoices where id = p_invoice and shop_id = p_shop for update; if not found then raise exception 'Invoice not found' using errcode = 'P0002'; end if;
  if lower(v.status) in ('paid','void','voided','refunded') then raise exception 'This invoice is %, so it cannot be changed.', lower(v.status) using errcode = '23514'; end if;
  if exists (select 1 from public.payments where invoice_id = p_invoice and not refunded) then raise exception 'This invoice already has a payment, so its prices are locked.' using errcode = '23514'; end if;
  if coalesce(v.coupon_discount,0) > 0 then raise exception 'Remove the coupon before changing prices, then add it again.' using errcode = '23514'; end if; return v; end $$;
revoke all on function public.invoice_open(uuid, uuid) from public, anon, authenticated;
create function public.invoice_lines_put(p_invoice uuid, p_lines jsonb) returns void language plpgsql security definer set search_path to '' as $$   -- same in-place save for an unpaid invoice
declare x jsonb; i int := 0; ids uuid[]; begin
  select coalesce(array_agg(id order by position nulls last, id),'{}') into ids from public.invoice_line_items where invoice_id = p_invoice;
  for x in select jsonb_array_elements(p_lines) loop i := i + 1;
    if ids[i] is null then insert into public.invoice_line_items (invoice_id, label, kind, price, detail, position) values (p_invoice, x->>'label', x->>'kind', (x->>'price')::numeric, nullif(x->'detail','null'), i);
    else update public.invoice_line_items set label = x->>'label', kind = x->>'kind', price = (x->>'price')::numeric, detail = nullif(x->'detail','null'), position = i where id = ids[i]; end if; end loop;
  delete from public.invoice_line_items where invoice_id = p_invoice and id = any (ids[i+1:]); end $$;
revoke all on function public.invoice_lines_put(uuid, jsonb) from public, anon, authenticated;
create function public.invoice_take_job(p_invoice uuid, p_job uuid, p_rate numeric, p_exempt boolean, p_new boolean) returns void language plpgsql security definer set search_path to '' as $$
declare s uuid := public.current_shop_id(); v public.invoices; was numeric; begin
  if auth.uid() is null or s is null or coalesce(public.current_shop_role()::text,'') not in ('shop_owner','manager','service_advisor','cashier') or not public.shop_can_write() then raise exception 'Checkout requires permission to take payments.' using errcode = '42501'; end if;
  v := public.invoice_open(p_invoice, s); if v.job_id is distinct from p_job then raise exception 'Invoice and job do not match.' using errcode = '22023'; end if;
  select sum(price) into was from public.invoice_line_items where invoice_id = p_invoice;
  perform public.invoice_lines_put(p_invoice, (select coalesce(jsonb_agg(jsonb_build_object('label', label, 'kind', kind, 'price', price, 'detail', detail) order by position nulls last, id),'[]') from public.job_line_items where job_id = p_job));
  update public.invoices set tax_rate_pct = p_rate, tax_exempt = p_exempt where id = p_invoice;
  insert into public.invoice_costs (invoice_id, shop_id, lines, total, unknown) select p_invoice, s, coalesce(jsonb_agg(jsonb_build_object('label', k.label, 'cost', c.cost)) filter (where k.kind <> 'labor'),'[]'), coalesce(sum(c.cost),0), count(*) filter (where k.kind <> 'labor' and c.cost is null) from public.job_line_items k left join public.job_line_costs c on c.line_id = k.id where k.job_id = p_job
    on conflict (invoice_id) do update set lines = excluded.lines, total = excluded.total, unknown = excluded.unknown, at = now();
  if not p_new then perform public.price_log(s, 'invoice', v.invoice_number, 'Invoice updated from the job', 'subtotal', was::text, (select sum(price)::text from public.invoice_line_items where invoice_id = p_invoice)); end if; end $$;
revoke all on function public.invoice_take_job(uuid, uuid, numeric, boolean, boolean) from public, anon; grant execute on function public.invoice_take_job(uuid, uuid, numeric, boolean, boolean) to authenticated;

create function public.invoice_items_save(p_invoice uuid, p_items jsonb) returns void language plpgsql security definer set search_path to '' as $$
declare s uuid := public.current_shop_id(); v public.invoices; o jsonb; n jsonb; begin
  if auth.uid() is null or s is null or coalesce(public.current_shop_role()::text,'') not in ('shop_owner','manager','service_advisor','cashier') or not public.shop_can_write() then raise exception 'Not permitted' using errcode = '42501'; end if;
  v := public.invoice_open(p_invoice, s);
  if v.job_id is not null then perform public.job_items_save(v.job_id, p_items); perform public.invoice_take_job(p_invoice, v.job_id, v.tax_rate_pct, v.tax_exempt, false); return; end if;
  if jsonb_array_length(p_items) < 1 then raise exception 'An invoice needs at least one line.' using errcode = '22023'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('label', k.label, 'kind', k.kind, 'price', k.price, 'detail', coalesce(k.detail,'{}'), 'cost', (select (c->>'cost')::numeric from public.invoice_costs ic, jsonb_array_elements(ic.lines) c where ic.invoice_id = p_invoice and c->>'label' = k.label limit 1)) order by k.position nulls last, k.id),'[]') into o from public.invoice_line_items k where k.invoice_id = p_invoice;
  n := public.price_lines(s, 'invoice', v.invoice_number, p_items, o); perform public.invoice_lines_put(p_invoice, n);
  insert into public.invoice_costs (invoice_id, shop_id, lines, total, unknown) select p_invoice, s, coalesce(jsonb_agg(jsonb_build_object('label', y->>'label', 'cost', y->'cost')) filter (where y->>'kind' <> 'labor'),'[]'), coalesce(sum((y->>'cost')::numeric),0), count(*) filter (where y->>'kind' <> 'labor' and y->>'cost' is null) from jsonb_array_elements(n) y
    on conflict (invoice_id) do update set lines = excluded.lines, total = excluded.total, unknown = excluded.unknown, at = now(); end $$;
revoke all on function public.invoice_items_save(uuid, jsonb) from public, anon; grant execute on function public.invoice_items_save(uuid, jsonb) to authenticated;

-- Lines of a finished invoice are frozen, whoever asks.
create function public.invoice_lines_frozen() returns trigger language plpgsql security definer set search_path to '' as $$ declare st text; begin
  if auth.uid() is not null then select lower(status) into st from public.invoices where id = coalesce(new.invoice_id, old.invoice_id); if st in ('paid','void','voided','refunded') then raise exception 'This invoice is %, so it cannot be changed.', st using errcode = '23514'; end if; end if; return coalesce(new, old); end $$;
revoke all on function public.invoice_lines_frozen() from public, anon, authenticated;
create trigger invoice_lines_frozen before insert or update or delete on public.invoice_line_items for each row execute function public.invoice_lines_frozen();
create function public.invoice_void_check() returns trigger language plpgsql security definer set search_path to '' as $$ begin
  if auth.uid() is not null and lower(new.status) in ('void','voided') and lower(old.status) not in ('void','voided') and not public.shop_can('void') then raise exception 'Your role cannot void invoices.' using errcode = '42501'; end if;
  if auth.uid() is not null and coalesce(new.manual_discount,0) > coalesce(old.manual_discount,0) and not public.shop_can('discount') then raise exception 'Your role cannot give discounts.' using errcode = '42501'; end if; return new; end $$;
revoke all on function public.invoice_void_check() from public, anon, authenticated;
create trigger invoice_void_check before update on public.invoices for each row execute function public.invoice_void_check();

-- Checkout: as before, but it carries the line details and costs over, and an unpaid invoice is refreshed from the job instead of refusing payment.
do $$ declare d text := pg_get_functiondef('public.dm_checkout_job(uuid,jsonb,numeric,boolean)'::regprocedure); n text; begin
  n := replace(d, $a$      raise exception 'This job has a different saved invoice. Review it in Invoices before taking payment.' using errcode='22023';$a$, $a$      if inv.customer_id <> j.customer_id or inv.vehicle_id <> j.vehicle_id then raise exception 'This job has a different saved invoice. Review it in Invoices before taking payment.' using errcode='22023'; end if;
      perform public.invoice_take_job(inv.id, j.id, p_rate, p_exempt, false);$a$); if n = d then raise exception 'dm_checkout_job changed (1)'; end if; d := n;
  n := replace(d, $a$  return iid;$a$, $a$  perform public.invoice_take_job(iid, j.id, p_rate, p_exempt, true);
  return iid;$a$); if n = d then raise exception 'dm_checkout_job changed (2)'; end if; execute n; end $$;

-- ---- 5. saved records: price settings follow the permissions; an employee on a PIN may clock in and out, and write (not edit) their own activity ------
create policy own_clock_read on public.shop_records for select to authenticated using (shop_id = (select public.current_shop_id()) and kind = 'timeclock' and data->>'empId' = (select public.staff_employee()));
do $$ declare d text := pg_get_functiondef('public.shop_records_save(jsonb)'::regprocedure); n text; begin
  n := replace(d, $a$    if k in ('employees','timeclock','commissionLog','activityLog') and not r = any (array['shop_owner','manager','platform_owner'])
      or k = 'settings' and not r = any (array['shop_owner','manager','platform_owner'])
      or r = 'accountant' then$a$, $a$    if k in ('employees','timeclock','commissionLog','activityLog') and not r = any (array['shop_owner','manager','platform_owner'])
        and not (coalesce(k = 'timeclock' and x->'data'->>'empId' = public.staff_employee() and not arch and not exists (select 1 from public.shop_records c where c.shop_id = s and c.kind = k and c.id = i and (c.data->>'empId' is distinct from public.staff_employee() or c.data->>'out' is not null)), false)
          or coalesce(k in ('commissionLog','activityLog') and public.staff_employee() is not null and not arch and not exists (select 1 from public.shop_records c where c.shop_id = s and c.kind = k and c.id = i), false))
      or k = 'settings' and not (case when i = 'permissions' then r in ('shop_owner','platform_owner') when i = 'serviceCatalog' then public.shop_can('default_price') or public.shop_can('packages') when i = 'oilPricing' then public.shop_can('packages') when i = 'pricing' then public.shop_can('labor_rate') else r = any (array['shop_owner','manager','platform_owner']) end)
      or r = 'accountant' then$a$); if n = d then raise exception 'shop_records_save changed: review first'; end if; execute n; end $$;
