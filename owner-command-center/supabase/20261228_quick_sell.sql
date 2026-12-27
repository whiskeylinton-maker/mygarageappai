-- DriveMetrik Release 1: business types, Quick Sell register, saved cash drawer, saved inventory. ADDITIVE ONLY.
-- Existing invoices, payments, customers, vehicles, jobs and billing are not changed. The only existing table touched is inventory_items (unused until now):
-- it gains optional columns. Existing tables cash_transactions, coupons, payments and shops are reused, not duplicated. Money is in cents.
alter table public.inventory_items add column if not exists sku text, add column if not exists barcode text, add column if not exists category text, add column if not exists department text,
  add column if not exists tax_category text not null default 'standard', add column if not exists track_stock boolean not null default true, add column if not exists quick_button boolean not null default false,
  add column if not exists reorder_qty int not null default 0, add column if not exists extra jsonb not null default '{}', add column if not exists archived_at timestamptz, add column if not exists updated_at timestamptz not null default now();
create unique index inventory_items_barcode on public.inventory_items (shop_id, barcode) where barcode is not null and archived_at is null;
create index inventory_items_shop on public.inventory_items (shop_id) where archived_at is null;

create table public.shop_operating (shop_id uuid primary key references public.shops(id) on delete cascade, modes text[] not null default '{}' check (modes <@ array['quick_lube','repair','tire','car_wash','detailing','quick_sell']::text[]),
  tax_categories jsonb not null default '{}' check (jsonb_typeof(tax_categories) = 'object' and length(tax_categories::text) < 2000), receipt_note text check (length(receipt_note) <= 300), updated_by uuid, updated_at timestamptz not null default now());

create table public.register_sessions (id uuid primary key, shop_id uuid not null references public.shops(id) on delete cascade, opened_by uuid not null, opened_at timestamptz not null default now(), opening_cents bigint not null check (opening_cents >= 0), opening_counts jsonb,
  closed_by uuid, closed_at timestamptz, expected_cents bigint, counted_cents bigint check (counted_cents >= 0), over_short_cents bigint, closing_counts jsonb, summary jsonb, notes text, check ((closed_at is null) = (counted_cents is null)));
create unique index register_one_open on public.register_sessions (shop_id) where closed_at is null;
create index register_sessions_shop on public.register_sessions (shop_id, opened_at desc);

create table public.retail_sales (id uuid primary key, shop_id uuid not null references public.shops(id) on delete cascade, sale_number text not null, session_id uuid not null references public.register_sessions(id), cashier_id uuid not null, customer_id uuid,
  subtotal_cents bigint not null check (subtotal_cents >= 0), discount_cents bigint not null default 0 check (discount_cents between 0 and subtotal_cents), discount_reason text, coupon_code text, tax_cents bigint not null check (tax_cents >= 0), total_cents bigint not null check (total_cents = subtotal_cents - discount_cents + tax_cents),
  tax_exempt boolean not null default false, tax_exempt_ref text, tendered_cents bigint, change_cents bigint not null default 0, refunded_cents bigint not null default 0 check (refunded_cents between 0 and total_cents),
  status text not null default 'completed' check (status in ('completed','partly_refunded','refunded','voided')), request jsonb not null, created_at timestamptz not null default now(), unique (shop_id, sale_number), unique (id, shop_id), foreign key (customer_id, shop_id) references public.customers(id, shop_id));
create index retail_sales_when on public.retail_sales (shop_id, created_at desc); create index retail_sales_session on public.retail_sales (session_id); create index retail_sales_customer on public.retail_sales (customer_id) where customer_id is not null;
create table public.retail_sale_lines (id uuid primary key default gen_random_uuid(), sale_id uuid not null, shop_id uuid not null, line_no int not null, item_id uuid references public.inventory_items(id) on delete set null, label text not null, sku text, department text not null, qty int not null check (qty between 1 and 9999),
  unit_price_cents bigint not null check (unit_price_cents >= 0), list_price_cents bigint, unit_cost_cents bigint, tax_category text not null, tax_rate_pct numeric not null, gross_cents bigint not null, discount_cents bigint not null, net_cents bigint not null check (net_cents = gross_cents - discount_cents and net_cents >= 0), tax_cents bigint not null,
  refunded_qty int not null default 0, refunded_cents bigint not null default 0, refunded_tax_cents bigint not null default 0, check (refunded_qty between 0 and qty), unique (sale_id, line_no), foreign key (sale_id, shop_id) references public.retail_sales(id, shop_id) on delete cascade);
create index retail_lines_shop on public.retail_sale_lines (shop_id); create index retail_lines_item on public.retail_sale_lines (item_id);
create table public.retail_sale_payments (id uuid primary key default gen_random_uuid(), sale_id uuid not null, shop_id uuid not null, method text not null check (method in ('cash','card','check','other')), amount_cents bigint not null check (amount_cents > 0), reference text, created_at timestamptz not null default now(), foreign key (sale_id, shop_id) references public.retail_sales(id, shop_id) on delete cascade);
create index retail_pay_sale on public.retail_sale_payments (sale_id); create index retail_pay_shop on public.retail_sale_payments (shop_id);
create table public.retail_refunds (id uuid primary key, sale_id uuid not null, shop_id uuid not null, session_id uuid references public.register_sessions(id), kind text not null check (kind in ('refund','void')), amount_cents bigint not null check (amount_cents >= 0), tax_cents bigint not null, payments jsonb not null, lines jsonb not null, reason text not null check (length(btrim(reason)) >= 3), restocked boolean not null,
  by_user uuid not null, created_at timestamptz not null default now(), foreign key (sale_id, shop_id) references public.retail_sales(id, shop_id) on delete cascade);
create index retail_refunds_sale on public.retail_refunds (sale_id); create index retail_refunds_when on public.retail_refunds (shop_id, created_at desc); create index retail_refunds_session on public.retail_refunds (session_id);
-- Every stock change, once. The unique rule makes a repeated request harmless.
create table public.inventory_movements (id bigint generated always as identity primary key, shop_id uuid not null references public.shops(id) on delete cascade, item_id uuid not null references public.inventory_items(id) on delete cascade, delta int not null, stock_after int not null,
  ref_type text not null check (ref_type in ('retail_sale','retail_refund','invoice','invoice_restore','adjust','receive','import')), ref_id uuid not null, note text, by_user uuid, created_at timestamptz not null default now(), unique (ref_type, ref_id, item_id));
create index inventory_movements_item on public.inventory_movements (item_id, created_at desc); create index inventory_movements_shop on public.inventory_movements (shop_id, created_at desc);

-- Staff read their own shop's records. Nobody writes them directly: only the functions below do, so totals, stock and cash always agree.
do $$ declare t text; begin
  foreach t in array array['shop_operating','register_sessions','retail_sales','retail_sale_lines','retail_sale_payments','retail_refunds','inventory_movements'] loop
    execute format('alter table public.%I enable row level security', t); execute format('revoke all on public.%I from public, anon, authenticated', t); execute format('grant select on public.%I to authenticated', t); execute format('grant select, insert, update, delete on public.%I to service_role', t);
    execute format('create policy own_shop on public.%I for select to authenticated using (shop_id = (select public.current_shop_id())%s)', t, case when t in ('shop_operating','inventory_movements') then '' else ' and (select public.current_shop_role())::text = any (array[''shop_owner'',''manager'',''service_advisor'',''cashier'',''accountant'',''platform_owner''])' end);
  end loop; end $$;

create function public.qs_shop(p_roles text[]) returns uuid language plpgsql stable security definer set search_path = '' as $$
declare s uuid := public.current_shop_id(); begin
  if auth.uid() is null or s is null or not (coalesce(public.current_shop_role()::text,'') = any (p_roles)) then raise exception 'Your role cannot do this.' using errcode = '42501'; end if;
  if not public.shop_can_write() then raise exception 'This account is read-only until a plan is active.' using errcode = '42501'; end if; return s; end $$;

-- Cash that should be in the drawer: opening + cash from invoices + cash from Quick Sell - cash refunds + paid in - paid out.
create function public.qs_drawer(p_session uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  with s as (select *, coalesce(closed_at, now()) til from public.register_sessions where id = p_session),
  inv as (select coalesce(sum(round(p.amount*100)),0)::bigint c from public.payments p, s where p.shop_id = s.shop_id and not p.refunded and p.method ilike '%cash%' and p.created_at >= s.opened_at and p.created_at < s.til),
  q as (select coalesce(sum(p.amount_cents),0)::bigint c from public.retail_sale_payments p join public.retail_sales r on r.id = p.sale_id where r.session_id = p_session and p.method = 'cash'),
  rf as (select coalesce(sum((x->>'amount_cents')::bigint),0)::bigint c from public.retail_refunds r, jsonb_array_elements(r.payments) x where r.session_id = p_session and x->>'method' = 'cash'),
  m as (select coalesce(sum(round(amount*100)) filter (where type='paid_in'),0)::bigint i, coalesce(sum(round(amount*100)) filter (where type='paid_out'),0)::bigint o from public.cash_transactions c, s where c.shop_id = s.shop_id and c.created_at >= s.opened_at and c.created_at < s.til)
  select jsonb_build_object('id', s.id, 'opened_at', s.opened_at, 'opened_by', s.opened_by, 'closed_at', s.closed_at, 'opening_cents', s.opening_cents, 'invoice_cash_cents', inv.c, 'retail_cash_cents', q.c, 'cash_refund_cents', rf.c, 'paid_in_cents', m.i, 'paid_out_cents', m.o,
    'expected_cents', s.opening_cents + inv.c + q.c - rf.c + m.i - m.o, 'counted_cents', s.counted_cents, 'over_short_cents', s.over_short_cents, 'notes', s.notes) from s, inv, q, rf, m $$;

create function public.register_state() returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s uuid := public.current_shop_id(); i uuid; d jsonb; begin
  if s is null or not (public.current_shop_role()::text = any (array['shop_owner','manager','service_advisor','cashier','accountant','platform_owner'])) then raise exception 'Your role cannot do this.' using errcode = '42501'; end if;
  select id into i from public.register_sessions where shop_id = s and closed_at is null; if i is null then return null; end if; d := public.qs_drawer(i);
  return d || jsonb_build_object('moves', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'type', type, 'category', category, 'memo', memo, 'cents', round(amount*100)::bigint, 'at', created_at) order by created_at), '[]') from public.cash_transactions where shop_id = s and created_at >= (d->>'opened_at')::timestamptz)); end $$;

create function public.register_open(p_id uuid, p_cents bigint, p_counts jsonb default null) returns jsonb language plpgsql security definer set search_path = '' as $$
declare s uuid := public.qs_shop(array['shop_owner','manager','service_advisor','cashier','platform_owner']); begin
  if p_id is null or p_cents is null or p_cents < 0 or p_cents > 10000000 then raise exception 'Enter the starting cash.' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('qs:'||s::text, 0));
  if not exists (select 1 from public.register_sessions where shop_id = s and closed_at is null) then insert into public.register_sessions (id, shop_id, opened_by, opening_cents, opening_counts) values (p_id, s, auth.uid(), p_cents, p_counts); end if;
  return public.register_state(); end $$;

create function public.register_cash(p_id uuid, p_type text, p_cents bigint, p_category text, p_memo text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare s uuid := public.qs_shop(array['shop_owner','manager','service_advisor','cashier','platform_owner']); begin
  if p_id is null or p_type not in ('paid_in','paid_out') or p_cents is null or p_cents <= 0 or p_cents > 10000000 or length(btrim(coalesce(p_memo,''))) < 2 then raise exception 'Enter an amount and what it was for.' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('qs:'||s::text, 0));
  if not exists (select 1 from public.register_sessions where shop_id = s and closed_at is null) then raise exception 'Open the register first.' using errcode = '23514'; end if;
  insert into public.cash_transactions (id, shop_id, employee_user_id, type, category, amount, memo, payment_method, created_at) values (p_id, s, auth.uid(), p_type, left(coalesce(nullif(btrim(p_category),''),'Other'),60), p_cents/100.0, left(btrim(p_memo),300), 'Cash', clock_timestamp()) on conflict (id) do nothing;
  return public.register_state(); end $$;

create function public.qs_stock(p_shop uuid, p_item uuid, p_delta int, p_type text, p_ref uuid, p_note text) returns int language plpgsql security definer set search_path = '' as $$
declare a int; begin
  select stock into a from public.inventory_items where id = p_item and shop_id = p_shop for update; if not found then return null; end if;
  if exists (select 1 from public.inventory_movements where ref_type = p_type and ref_id = p_ref and item_id = p_item) then return a; end if;
  update public.inventory_items set stock = stock + p_delta, updated_at = now() where id = p_item returning stock into a;
  insert into public.inventory_movements (shop_id, item_id, delta, stock_after, ref_type, ref_id, note, by_user) values (p_shop, p_item, p_delta, a, p_type, p_ref, left(p_note,200), auth.uid()); return a; end $$;

create function public.qs_sale_json(p_id uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select (to_jsonb(s) - 'request') || jsonb_build_object('lines', (select jsonb_agg(to_jsonb(l) - 'shop_id' order by l.line_no) from public.retail_sale_lines l where l.sale_id = s.id), 'payments', (select coalesce(jsonb_agg(jsonb_build_object('method', p.method, 'amount_cents', p.amount_cents, 'reference', p.reference) order by p.created_at, p.id), '[]') from public.retail_sale_payments p where p.sale_id = s.id),
   'refunds', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'kind', r.kind, 'amount_cents', r.amount_cents, 'payments', r.payments, 'reason', r.reason, 'created_at', r.created_at) order by r.created_at), '[]') from public.retail_refunds r where r.sale_id = s.id)) from public.retail_sales s where s.id = p_id $$;

-- One sale, one transaction: lines, tax, payments and stock are all saved, or none are. Sending the same sale again returns the first one.
create function public.retail_checkout(p jsonb) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_shop uuid := public.qs_shop(array['shop_owner','manager','service_advisor','cashier','platform_owner']); v_id uuid := (p->>'id')::uuid; v_ses uuid; v_old public.retail_sales; it jsonb; inv public.inventory_items; n int := 0; q int; up bigint; ls jsonb[] := '{}'; ln jsonb;
  g bigint[] := '{}'; d bigint[] := '{}'; t bigint[] := '{}'; r numeric[] := '{}'; v_sub bigint := 0; v_disc bigint; v_code text := upper(btrim(coalesce(p->>'coupon',''))); v_cpn public.coupons; v_std numeric; v_cats jsonb; v_ex boolean := coalesce((p->>'tax_exempt')::boolean,false); v_cat text; v_rate numeric; v_left bigint; k int; rr numeric;
  v_tax bigint := 0; v_total bigint; pm jsonb; v_paid bigint := 0; v_cash bigint := 0; v_amt bigint; v_tend bigint; v_cust uuid := nullif(p->>'customer_id','')::uuid; v_no int; v_low jsonb := '[]'; st int; c record;
begin
  if v_id is null then raise exception 'A sale id is required.' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('qs:'||v_shop::text, 0));
  select * into v_old from public.retail_sales where id = v_id;
  if found then
    if v_old.shop_id <> v_shop then raise exception 'Not permitted' using errcode = '42501'; end if;
    if v_old.request <> p then raise exception 'That sale was already completed with different items. Check the receipt before charging again.' using errcode = '23514'; end if;
    return public.qs_sale_json(v_id) || '{"repeat":true}';
  end if;
  select id into v_ses from public.register_sessions where shop_id = v_shop and closed_at is null; if v_ses is null then raise exception 'Open the register first.' using errcode = '23514'; end if;
  if jsonb_typeof(p->'items') is distinct from 'array' or jsonb_array_length(p->'items') not between 1 and 200 then raise exception 'Add at least one item.' using errcode = '22023'; end if;
  select tax_rate_pct into v_std from public.shops where id = v_shop; select tax_categories into v_cats from public.shop_operating where shop_id = v_shop; v_cats := coalesce(v_cats,'{}');
  if v_cust is not null and not exists (select 1 from public.customers where id = v_cust and shop_id = v_shop) then raise exception 'Customer not found in this shop.' using errcode = 'P0002'; end if;
  for it in select value from jsonb_array_elements(p->'items') loop
    n := n + 1; q := (it->>'qty')::int; inv := null;
    if q is null or q < 1 or q > 9999 then raise exception 'Check the quantity on line %.', n using errcode = '22023'; end if;
    if nullif(it->>'item_id','') is not null then select * into inv from public.inventory_items where id = (it->>'item_id')::uuid and shop_id = v_shop and archived_at is null; if not found then raise exception 'An item on this sale is no longer in your list. Remove it and add it again.' using errcode = 'P0002'; end if; end if;
    up := coalesce((it->>'unit_price_cents')::bigint, round(inv.sell_price*100)::bigint); if up is null or up < 0 or up > 100000000 then raise exception 'Check the price on line %.', n using errcode = '22023'; end if;
    if coalesce(inv.name, btrim(it->>'label'), '') = '' then raise exception 'Line % needs a name.', n using errcode = '22023'; end if;
    v_cat := coalesce(inv.tax_category, nullif(it->>'tax_category',''), 'standard'); v_rate := case when v_cat = 'exempt' then 0 when v_cat = 'standard' then coalesce(v_std,0) else (v_cats->v_cat->>'rate')::numeric end;
    if v_rate is null then raise exception 'Unknown tax type on line %.', n using errcode = '22023'; end if; if v_ex then v_rate := 0; end if;
    ls := ls || jsonb_build_object('item', inv.id, 'track', coalesce(inv.track_stock,false), 'label', left(coalesce(inv.name, btrim(it->>'label')),120), 'sku', coalesce(inv.sku, inv.part_number), 'dept', left(coalesce(inv.department, nullif(it->>'department',''), 'quick_sell'),30), 'q', q, 'up', up, 'list', round(inv.sell_price*100)::bigint, 'cost', round(inv.cost*100)::bigint, 'cat', v_cat);
    g := g || (up*q); d := d || 0::bigint; t := t || 0::bigint; r := r || v_rate; v_sub := v_sub + up*q;
  end loop;
  v_disc := coalesce((p->>'discount_cents')::bigint,0); if v_disc < 0 or v_disc > v_sub then raise exception 'The discount is more than the sale.' using errcode = '22023'; end if;
  if v_code <> '' then
    select * into v_cpn from public.coupons cc where cc.shop_id = v_shop and upper(cc.code) = v_code limit 1;
    if not found or not v_cpn.active then raise exception 'That coupon is not active.' using errcode = '23514'; end if;
    if v_cpn.expires_on is not null and v_cpn.expires_on < (now() at time zone 'America/Chicago')::date then raise exception 'That coupon has expired.' using errcode = '23514'; end if;
    if v_sub < round(coalesce(v_cpn.min_total,0)*100) then raise exception 'That coupon needs a bigger sale.' using errcode = '23514'; end if;
    v_disc := least(v_sub, v_disc + case when v_cpn.discount_type = 'percent' then round(v_sub * v_cpn.discount_value / 100)::bigint else round(v_cpn.discount_value*100)::bigint end);
  end if;
  if v_disc > 0 then v_left := v_disc; for k in 1..n loop d[k] := floor(v_disc::numeric * g[k] / v_sub)::bigint; v_left := v_left - d[k]; end loop;
    while v_left > 0 loop for k in 1..n loop exit when v_left = 0; if d[k] < g[k] then d[k] := d[k] + 1; v_left := v_left - 1; end if; end loop; end loop; end if;
  for rr in select distinct x from unnest(r) x where x > 0 loop   -- tax is worked out once per tax rate, then shared across the lines to the cent
    v_left := 0; for k in 1..n loop if r[k] = rr then v_left := v_left + g[k] - d[k]; end if; end loop; v_left := round(v_left * rr / 100)::bigint; v_tax := v_tax + v_left;
    for k in 1..n loop if r[k] = rr then t[k] := floor((g[k]-d[k]) * rr / 100)::bigint; v_left := v_left - t[k]; end if; end loop;
    for k in 1..n loop exit when v_left <= 0; if r[k] = rr and g[k] > d[k] then t[k] := t[k] + 1; v_left := v_left - 1; end if; end loop;
  end loop;
  v_total := v_sub - v_disc + v_tax;
  if (p->>'expected_total_cents')::bigint is distinct from v_total then raise exception 'The total is now $%. Check it with the customer and try again.', to_char(v_total/100.0,'FM999999990.00') using errcode = '23514'; end if;
  if v_total > 0 and (jsonb_typeof(p->'payments') is distinct from 'array' or jsonb_array_length(p->'payments') not between 1 and 10) then raise exception 'Add a payment.' using errcode = '22023'; end if;
  for pm in select value from jsonb_array_elements(case when v_total > 0 then p->'payments' else '[]'::jsonb end) loop
    v_amt := (pm->>'amount_cents')::bigint; if v_amt is null or v_amt <= 0 or coalesce(pm->>'method','') not in ('cash','card','check','other') then raise exception 'Check the payment amounts.' using errcode = '22023'; end if;
    if pm->>'method' = 'card' and (pm->>'approved')::boolean is distinct from true then raise exception 'Confirm the card was approved on your terminal first.' using errcode = '23514'; end if;
    v_paid := v_paid + v_amt; if pm->>'method' = 'cash' then v_cash := v_cash + v_amt; end if;
  end loop;
  if v_paid <> v_total then raise exception 'The payments do not add up to the total.' using errcode = '23514'; end if;
  v_tend := case when v_cash > 0 then coalesce((p->>'tendered_cents')::bigint, v_cash) end; if v_tend < v_cash then raise exception 'The cash received is less than the cash due.' using errcode = '23514'; end if;
  select coalesce(max(substring(sale_number from 4)::int),1000) + 1 into v_no from public.retail_sales where shop_id = v_shop;
  insert into public.retail_sales (id, shop_id, sale_number, session_id, cashier_id, customer_id, subtotal_cents, discount_cents, discount_reason, coupon_code, tax_cents, total_cents, tax_exempt, tax_exempt_ref, tendered_cents, change_cents, request, created_at)
    values (v_id, v_shop, 'QS-'||v_no, v_ses, auth.uid(), v_cust, v_sub, v_disc, left(p->>'discount_reason',120), nullif(v_code,''), v_tax, v_total, v_ex, left(p->>'tax_exempt_ref',60), v_tend, coalesce(v_tend - v_cash,0), p, clock_timestamp());
  for k in 1..n loop ln := ls[k];
    insert into public.retail_sale_lines (sale_id, shop_id, line_no, item_id, label, sku, department, qty, unit_price_cents, list_price_cents, unit_cost_cents, tax_category, tax_rate_pct, gross_cents, discount_cents, net_cents, tax_cents)
      values (v_id, v_shop, k, (ln->>'item')::uuid, ln->>'label', ln->>'sku', ln->>'dept', (ln->>'q')::int, (ln->>'up')::bigint, (ln->>'list')::bigint, (ln->>'cost')::bigint, ln->>'cat', r[k], g[k], d[k], g[k]-d[k], t[k]);
  end loop;
  insert into public.retail_sale_payments (sale_id, shop_id, method, amount_cents, reference) select v_id, v_shop, x->>'method', (x->>'amount_cents')::bigint, left(x->>'reference',60) from jsonb_array_elements(case when v_total > 0 then p->'payments' else '[]'::jsonb end) x;
  for c in select (x->>'item')::uuid item, sum((x->>'q')::int)::int qty, max(x->>'label') label from unnest(ls) x where (x->>'track')::boolean group by 1 order by 1 loop
    st := public.qs_stock(v_shop, c.item, -c.qty, 'retail_sale', v_id, 'Quick Sell QS-'||v_no); if st <= (select reorder_point from public.inventory_items where id = c.item) then v_low := v_low || jsonb_build_object('name', c.label, 'stock', st); end if; end loop;
  return public.qs_sale_json(v_id) || jsonb_build_object('low_stock', v_low);
end $$;

-- Returns: chosen lines and quantities, to the cent, never more than was paid. Voids: the whole sale, only while the same register is open.
create function public.retail_refund(p jsonb) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_shop uuid := public.qs_shop(array['shop_owner','manager','platform_owner']); v_id uuid := (p->>'id')::uuid; sl public.retail_sales; v_ses uuid; v_kind text := coalesce(p->>'kind','refund'); x jsonb; ln public.retail_sale_lines; q int; a bigint; tx bigint; v_amt bigint := 0; v_tax bigint := 0; v_lines jsonb := '[]'; v_pay jsonb; v_restock boolean := coalesce((p->>'restock')::boolean,true); v_method text := p->>'method'; c record; v_track boolean;
begin
  if v_id is null or length(btrim(coalesce(p->>'reason',''))) < 3 then raise exception 'Say why this is being returned.' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('qs:'||v_shop::text, 0));
  select * into sl from public.retail_sales where id = (p->>'sale_id')::uuid and shop_id = v_shop for update; if not found then raise exception 'Sale not found.' using errcode = 'P0002'; end if;
  if exists (select 1 from public.retail_refunds where id = v_id) then return public.qs_sale_json(sl.id) || '{"repeat":true}'; end if;
  if sl.status in ('refunded','voided') then raise exception 'This sale is already %.', sl.status using errcode = '23514'; end if;
  select id into v_ses from public.register_sessions where shop_id = v_shop and closed_at is null;
  if v_kind = 'void' then
    if sl.refunded_cents > 0 then raise exception 'Part of this sale was already refunded. Refund the rest instead.' using errcode = '23514'; end if;
    if v_ses is distinct from sl.session_id then raise exception 'That register is closed. Use a refund instead.' using errcode = '23514'; end if;
    select jsonb_agg(jsonb_build_object('line_id', id, 'qty', qty)) into v_lines from public.retail_sale_lines where sale_id = sl.id; select coalesce(jsonb_agg(jsonb_build_object('method', method, 'amount_cents', amount_cents)),'[]') into v_pay from public.retail_sale_payments where sale_id = sl.id;
    p := p || jsonb_build_object('lines', v_lines); v_lines := '[]';
  elsif v_kind <> 'refund' or coalesce(v_method,'') not in ('cash','card','check','other') then raise exception 'Choose how the money is returned.' using errcode = '22023'; end if;
  if (v_kind = 'void' and exists (select 1 from jsonb_array_elements(v_pay) y where y->>'method' = 'card') or v_method = 'card') and (p->>'approved')::boolean is distinct from true then raise exception 'Return the money on your card terminal first, then confirm it.' using errcode = '23514'; end if;
  if v_kind = 'refund' and v_method = 'cash' and v_ses is null then raise exception 'Open the register first.' using errcode = '23514'; end if;
  if jsonb_typeof(p->'lines') is distinct from 'array' or jsonb_array_length(p->'lines') = 0 then raise exception 'Choose what is being returned.' using errcode = '22023'; end if;
  for x in select value from jsonb_array_elements(p->'lines') loop
    select * into ln from public.retail_sale_lines where id = (x->>'line_id')::uuid and sale_id = sl.id for update; if not found then raise exception 'That item is not on this sale.' using errcode = 'P0002'; end if;
    q := (x->>'qty')::int; if q is null or q < 1 or ln.refunded_qty + q > ln.qty then raise exception 'You can return at most % of %.', ln.qty - ln.refunded_qty, ln.label using errcode = '23514'; end if;
    a := round((ln.net_cents + ln.tax_cents)::numeric * (ln.refunded_qty + q) / ln.qty)::bigint - ln.refunded_cents; tx := round(ln.tax_cents::numeric * (ln.refunded_qty + q) / ln.qty)::bigint - ln.refunded_tax_cents;
    update public.retail_sale_lines set refunded_qty = refunded_qty + q, refunded_cents = refunded_cents + a, refunded_tax_cents = refunded_tax_cents + tx where id = ln.id;
    v_amt := v_amt + a; v_tax := v_tax + tx; v_lines := v_lines || jsonb_build_object('line_id', ln.id, 'item_id', ln.item_id, 'label', ln.label, 'department', ln.department, 'qty', q, 'amount_cents', a, 'tax_cents', tx, 'cost_cents', case when v_restock then ln.unit_cost_cents * q else 0 end);
  end loop;
  if v_kind = 'refund' then if (p->>'expected_cents')::bigint is distinct from v_amt then raise exception 'The refund is $%. Check it and try again.', to_char(v_amt/100.0,'FM999999990.00') using errcode = '23514'; end if; v_pay := case when v_amt > 0 then jsonb_build_array(jsonb_build_object('method', v_method, 'amount_cents', v_amt)) else '[]'::jsonb end; end if;
  insert into public.retail_refunds (id, sale_id, shop_id, session_id, kind, amount_cents, tax_cents, payments, lines, reason, restocked, by_user, created_at) values (v_id, sl.id, v_shop, v_ses, v_kind, v_amt, v_tax, v_pay, v_lines, left(btrim(p->>'reason'),300), v_restock, auth.uid(), clock_timestamp());
  update public.retail_sales set refunded_cents = refunded_cents + v_amt, status = case when v_kind = 'void' then 'voided' when not exists (select 1 from public.retail_sale_lines where sale_id = sl.id and refunded_qty < qty) then 'refunded' else 'partly_refunded' end where id = sl.id;
  if v_restock then for c in select (y->>'item_id')::uuid item, sum((y->>'qty')::int)::int qty from jsonb_array_elements(v_lines) y where y->>'item_id' is not null group by 1 order by 1 loop
    select exists (select 1 from public.inventory_movements where ref_type = 'retail_sale' and ref_id = sl.id and item_id = c.item) into v_track; if v_track then perform public.qs_stock(v_shop, c.item, c.qty, 'retail_refund', v_id, v_kind||' of '||sl.sale_number); end if; end loop; end if;
  insert into public.audit_log (shop_id, actor_user_id, action, detail) values (v_shop, auth.uid(), 'retail_'||v_kind, jsonb_build_object('sale', sl.sale_number, 'amount_cents', v_amt, 'reason', left(btrim(p->>'reason'),300)));
  return public.qs_sale_json(sl.id);
end $$;

-- Stock changes from the other screens (invoices, counts, deliveries). Same exactly-once rule. p_ref: the invoice, or a fresh id per change.
create function public.inventory_apply(p_type text, p_ref uuid, p_rows jsonb, p_note text default null) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_shop uuid; x record; o jsonb := '{}'; begin
  v_shop := public.qs_shop(case when p_type in ('invoice','invoice_restore') then array['shop_owner','manager','service_advisor','cashier','platform_owner'] else array['shop_owner','manager','shop_foreman','platform_owner'] end);
  if p_ref is null or p_type not in ('invoice','invoice_restore','adjust','receive') or jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) not between 1 and 500 then raise exception 'Check the stock change.' using errcode = '22023'; end if;
  if p_type in ('invoice','invoice_restore') and not exists (select 1 from public.invoices where id = p_ref and shop_id = v_shop) then raise exception 'Invoice not found.' using errcode = 'P0002'; end if;
  for x in select (y->>'item_id')::uuid item, sum((y->>'delta')::int)::int delta from jsonb_array_elements(p_rows) y group by 1 order by 1 loop
    if x.delta is null or abs(x.delta) > 1000000 then raise exception 'Check the stock change.' using errcode = '22023'; end if; if p_type = 'invoice' and x.delta > 0 or p_type = 'invoice_restore' and x.delta < 0 then raise exception 'Check the stock change.' using errcode = '22023'; end if;
    o := o || jsonb_build_object(x.item::text, public.qs_stock(v_shop, x.item, x.delta, p_type, p_ref, p_note)); end loop; return o; end $$;

-- Shop sales for a period: invoices and Quick Sell side by side, each counted once. This is the shop's own money, never DriveMetrik subscriptions.
create function public.shop_sales_report(p_from timestamptz, p_to timestamptz) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s uuid := public.current_shop_id(); o jsonb; begin
  if s is null or not (public.current_shop_role()::text = any (array['shop_owner','manager','accountant','platform_owner'])) then raise exception 'Only the owner, a manager or the accountant can see sales totals.' using errcode = '42501'; end if;
  with ip as (select p.invoice_id, p.method, round(p.amount*100)::bigint c from public.payments p where p.shop_id = s and p.invoice_id is not null and not p.refunded and p.created_at >= p_from and p.created_at < p_to),
  r as (select * from public.retail_sales where shop_id = s and status <> 'voided' and created_at >= p_from and created_at < p_to), l as (select l.* from public.retail_sale_lines l join r on r.id = l.sale_id), rp as (select p.* from public.retail_sale_payments p join r on r.id = p.sale_id),
  f as (select * from public.retail_refunds where shop_id = s and kind = 'refund' and created_at >= p_from and created_at < p_to), fl as (select y.* from f, jsonb_to_recordset(f.lines) as y(department text, amount_cents bigint, tax_cents bigint, cost_cents bigint))
  select jsonb_build_object('invoices', (select jsonb_build_object('count', count(distinct invoice_id), 'collected_cents', coalesce(sum(c),0)) from ip), 'invoice_methods', (select coalesce(jsonb_object_agg(m,c),'{}') from (select method m, sum(c) c from ip group by 1) z),
   'retail', (select jsonb_build_object('count', count(*), 'gross_cents', coalesce(sum(subtotal_cents),0), 'discount_cents', coalesce(sum(discount_cents),0), 'tax_cents', coalesce(sum(tax_cents),0), 'total_cents', coalesce(sum(total_cents),0)) from r), 'retail_methods', (select coalesce(jsonb_object_agg(m,c),'{}') from (select method m, sum(amount_cents) c from rp group by 1) z),
   'refunds', (select jsonb_build_object('count', count(*), 'total_cents', coalesce(sum(amount_cents),0), 'tax_cents', coalesce(sum(tax_cents),0)) from f), 'refund_methods', (select coalesce(jsonb_object_agg(m,c),'{}') from (select y->>'method' m, sum((y->>'amount_cents')::bigint) c from f, jsonb_array_elements(f.payments) y group by 1) z),
   'departments', (select coalesce(jsonb_object_agg(d,c),'{}') from (select d, sum(c) c from (select department d, net_cents c from l union all select department, -(amount_cents - tax_cents) from fl) u group by 1) z),
   'cost_cents', (select coalesce(sum(unit_cost_cents*qty),0) from l) - (select coalesce(sum(cost_cents),0) from fl), 'lines_without_cost', (select count(*) from l where unit_cost_cents is null),
   'cashiers', (select coalesce(jsonb_agg(z order by z->>'name'),'[]') from (select jsonb_build_object('name', nm, 'count', count(*), 'total_cents', sum(total_cents)) z from (select r.*, coalesce(nullif(btrim(left(request->>'staff_name',60)),''), (select display_name from public.profiles where id = cashier_id), 'Staff') nm from r) rr group by nm) q),
   'top', (select coalesce(jsonb_agg(z),'[]') from (select jsonb_build_object('label', label, 'qty', sum(qty), 'net_cents', sum(net_cents)) z from l group by label order by sum(net_cents) desc limit 10) q)) into o;
  return o || jsonb_build_object('collected_cents', (o->'invoices'->>'collected_cents')::bigint + (o->'retail'->>'total_cents')::bigint - (o->'refunds'->>'total_cents')::bigint); end $$;

create function public.register_close(p_id uuid, p_counted bigint, p_counts jsonb default null, p_notes text default null) returns jsonb language plpgsql security definer set search_path = '' as $$
declare s uuid := public.qs_shop(array['shop_owner','manager','service_advisor','cashier','platform_owner']); d jsonb; r public.register_sessions; begin
  if p_counted is null or p_counted < 0 then raise exception 'Count the drawer first.' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('qs:'||s::text, 0)); select * into r from public.register_sessions where id = p_id and shop_id = s for update; if not found then raise exception 'Register not found.' using errcode = 'P0002'; end if;
  if r.closed_at is null then d := public.qs_drawer(p_id);
    update public.register_sessions set closed_at = clock_timestamp(), closed_by = auth.uid(), counted_cents = p_counted, expected_cents = (d->>'expected_cents')::bigint, over_short_cents = p_counted - (d->>'expected_cents')::bigint, closing_counts = p_counts, notes = left(p_notes,500), summary = d where id = p_id;
    insert into public.audit_log (shop_id, actor_user_id, action, detail) values (s, auth.uid(), 'register_close', jsonb_build_object('session', p_id, 'counted_cents', p_counted, 'expected_cents', d->'expected_cents')); end if;
  select * into r from public.register_sessions where id = p_id; return r.summary || jsonb_build_object('closed_at', r.closed_at, 'counted_cents', r.counted_cents, 'expected_cents', r.expected_cents, 'over_short_cents', r.over_short_cents, 'notes', r.notes); end $$;

create function public.shop_operating_save(p jsonb) returns jsonb language plpgsql security definer set search_path = '' as $$
declare s uuid := public.current_shop_id(); o public.shop_operating; k text; v jsonb; begin   -- allowed even before a plan is active, like the other shop details
  if s is null or not (public.current_shop_role()::text = any (array['shop_owner','manager','platform_owner'])) then raise exception 'Only the owner or a manager can change this.' using errcode = '42501'; end if;
  insert into public.shop_operating (shop_id) values (s) on conflict do nothing;
  if p ? 'tax_categories' then for k, v in select * from jsonb_each(p->'tax_categories') loop if k !~ '^[a-z0-9_]{2,30}$' or k in ('standard','exempt') or length(btrim(coalesce(v->>'name',''))) < 2 or (v->>'rate')::numeric is null or (v->>'rate')::numeric not between 0 and 25 then raise exception 'Check the tax type names and rates.' using errcode = '22023'; end if; end loop; end if;
  update public.shop_operating set modes = case when p ? 'modes' then (select coalesce(array_agg(distinct x),'{}') from jsonb_array_elements_text(p->'modes') x) else modes end, tax_categories = coalesce(p->'tax_categories', tax_categories), receipt_note = case when p ? 'receipt_note' then nullif(btrim(p->>'receipt_note'),'') else receipt_note end, updated_by = auth.uid(), updated_at = now() where shop_id = s returning * into o; return to_jsonb(o); end $$;

do $$ declare f text; begin
  for f in select oid::regprocedure::text from pg_proc where pronamespace = 'public'::regnamespace and proname in ('qs_shop','qs_drawer','qs_stock','qs_sale_json','register_state','register_open','register_cash','register_close','retail_checkout','retail_refund','inventory_apply','shop_sales_report','shop_operating_save') loop execute format('revoke all on function %s from public, anon, authenticated', f); end loop;
  for f in select oid::regprocedure::text from pg_proc where pronamespace = 'public'::regnamespace and proname in ('register_state','register_open','register_cash','register_close','retail_checkout','retail_refund','inventory_apply','shop_sales_report','shop_operating_save') loop execute format('grant execute on function %s to authenticated', f); end loop; end $$;
