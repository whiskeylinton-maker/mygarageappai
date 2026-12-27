-- DriveMetrik: vehicle intelligence. PURELY ADDITIVE: creates new tables, functions and rules only.
-- No existing table, function, policy or row is changed, removed or rewritten. Full removal: rollback_20261227_vehicle_intelligence.sql
create function public.vi_key(t text) returns text language sql immutable set search_path = '' as $$ select lower(regexp_replace(coalesce(t,''),'[^a-zA-Z0-9]','','g')) $$;

-- 1) Vehicle reference (NHTSA vPIC and EPA fuel economy data; US government sources). Signed-in users read; only the server writes.
create table public.vehicle_makes (id int primary key, name text not null, make_key text generated always as (public.vi_key(name)) stored, types text[] not null default '{}', updated_at timestamptz not null default now());
create index vehicle_makes_key on public.vehicle_makes (make_key);
create table public.vehicle_models (make_id int not null references public.vehicle_makes(id), model_id int not null, name text not null, updated_at timestamptz not null default now(), primary key (make_id, model_id));
create table public.vehicle_model_years (make_id int not null, year int not null check (year between 1900 and 2100), model_id int not null, primary key (make_id, year, model_id), foreign key (make_id, model_id) references public.vehicle_models(make_id, model_id));
create table public.vehicle_model_fetches (make_id int not null, year int not null, fetched_at timestamptz not null default now(), models int not null, primary key (make_id, year));
create table public.vehicle_configs (id bigint generated always as identity primary key, year int not null check (year between 1900 and 2100), make text not null, model text not null, base_model text,
  make_key text generated always as (public.vi_key(make)) stored, model_key text generated always as (public.vi_key(model)) stored, base_key text generated always as (public.vi_key(base_model)) stored,
  engine text, displacement_l numeric(4,1), cylinders int, fuel text, aspiration text, transmission text, drive text, body text,
  source text not null check (source in ('EPA')), source_id text not null, updated_at timestamptz not null default now(), unique (source, source_id));
create index vehicle_configs_find on public.vehicle_configs (year, make_key, model_key);
create index vehicle_configs_base on public.vehicle_configs (year, make_key, base_key);
-- VIN decode cache. Holds the VIN pattern only (serial number masked), never a customer's full VIN. Server only.
create table public.vin_decodes (pattern text not null, model_year int not null default 0, data jsonb not null, fetched_at timestamptz not null default now(), primary key (pattern, model_year), check (pattern ~ '\*'));

-- 2) Extra facts about a shop's own vehicle. Separate table, so the existing vehicles table is untouched.
create table public.vehicle_details (vehicle_id uuid primary key, shop_id uuid not null, fuel text, aspiration text, displacement_l numeric(4,1), cylinders int, engine_config text, engine_code text, body text,
  modified boolean not null default false, modified_note text, confirmed_source text check (confirmed_source in ('vin','plate','existing','manual')), confirmed_at timestamptz, updated_at timestamptz not null default now(),
  foreign key (vehicle_id, shop_id) references public.vehicles(id, shop_id) on delete cascade);
create index vehicle_details_shop on public.vehicle_details (shop_id);

-- 3) Service specifications and filters. shop_id = private to that shop; shop_id null = shared, managed by the platform owner only.
create table public.service_specs (id uuid primary key default gen_random_uuid(), shop_id uuid references public.shops(id) on delete cascade,
  year_from int not null check (year_from between 1900 and 2100), year_to int not null check (year_to between 1900 and 2100), make text not null, model text not null, engine text, all_engines boolean not null default false,
  make_key text generated always as (public.vi_key(make)) stored, model_key text generated always as (public.vi_key(model)) stored,
  item text not null check (item ~ '^[a-z0-9_]{2,40}$'), value text not null check (length(value) between 1 and 300), note text,
  source_type text not null check (source_type in ('oem','catalog','shop_verified','historical')), source_ref text, status text not null default 'needs_check' check (status in ('verified','needs_check')),
  share_requested boolean not null default false, created_by uuid, created_at timestamptz not null default now(), verified_by uuid, verified_at timestamptz, superseded_at timestamptz, superseded_by uuid, check (year_to >= year_from));
create index service_specs_find on public.service_specs (make_key, model_key) where superseded_at is null;
create index service_specs_shop on public.service_specs (shop_id);
create table public.filter_fitments (id uuid primary key default gen_random_uuid(), shop_id uuid references public.shops(id) on delete cascade,
  category text not null check (category in ('oil','engine_air','cabin_air','fuel','diesel_fuel','fuel_water','transmission','hydraulic','other')), brand text not null check (length(brand) between 1 and 60), part_number text not null check (length(part_number) between 1 and 60),
  part_key text generated always as (public.vi_key(part_number)) stored, brand_key text generated always as (public.vi_key(brand)) stored,
  year_from int not null check (year_from between 1900 and 2100), year_to int not null check (year_to between 1900 and 2100), make text not null, model text not null, engine text, all_engines boolean not null default false,
  make_key text generated always as (public.vi_key(make)) stored, model_key text generated always as (public.vi_key(model)) stored, qualifiers text,
  source_type text not null check (source_type in ('oem','catalog','shop_verified','historical')), source_ref text, status text not null default 'needs_check' check (status in ('verified','needs_check')),
  share_requested boolean not null default false, created_by uuid, created_at timestamptz not null default now(), verified_by uuid, verified_at timestamptz, superseded_at timestamptz, superseded_by uuid, check (year_to >= year_from));
create index filter_fitments_find on public.filter_fitments (make_key, model_key) where superseded_at is null;
create index filter_fitments_shop on public.filter_fitments (shop_id);
create table public.filter_crossrefs (id uuid primary key default gen_random_uuid(), shop_id uuid references public.shops(id) on delete cascade, brand text not null, part_number text not null, alt_brand text not null, alt_part_number text not null,
  part_key text generated always as (public.vi_key(part_number)) stored, brand_key text generated always as (public.vi_key(brand)) stored,
  source_type text not null check (source_type in ('oem','catalog','shop_verified','historical')), source_ref text, status text not null default 'needs_check' check (status in ('verified','needs_check')),
  created_by uuid, created_at timestamptz not null default now(), verified_by uuid, verified_at timestamptz, superseded_at timestamptz, superseded_by uuid);
create index filter_crossrefs_find on public.filter_crossrefs (part_key) where superseded_at is null;
create index filter_crossrefs_shop on public.filter_crossrefs (shop_id);

-- 4) Each shop's own filter brand choices.
create table public.shop_filter_settings (shop_id uuid primary key references public.shops(id) on delete cascade, brands jsonb not null default '{}', prioritize_preferred boolean not null default true, show_alternatives boolean not null default true,
  check_stock boolean not null default true, confirm_substitutes boolean not null default true check (confirm_substitutes), updated_by uuid, updated_at timestamptz not null default now(), check (jsonb_typeof(brands) = 'object' and length(brands::text) < 4000));

-- 5) Lookup log: rate limits and usage counts. No VIN and no plate is stored.
create table public.vehicle_lookups (id bigint generated always as identity primary key, shop_id uuid not null references public.shops(id) on delete cascade, user_id uuid not null, kind text not null check (kind in ('vin','plate_shop','plate_external')), created_at timestamptz not null default now());
create index vehicle_lookups_recent on public.vehicle_lookups (user_id, kind, created_at);
create index vehicle_lookups_shop on public.vehicle_lookups (shop_id);

-- Rules -----------------------------------------------------------------------------------------------------------------
create function public.vi_can_verify() returns boolean language sql stable set search_path = '' as $$ select coalesce(public.current_shop_role()::text in ('shop_owner','manager','shop_foreman','platform_owner'), false) $$;
create function public.vi_can_manage() returns boolean language sql stable set search_path = '' as $$ select coalesce(public.current_shop_role()::text in ('shop_owner','manager','platform_owner'), false) $$;

-- Who may call something "verified", and what it takes. Applies to every write path.
create function public.vi_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'UPDATE' then   -- history is never rewritten: a correction is a new row
    if (to_jsonb(new) - array['superseded_at','superseded_by','share_requested','make_key','model_key','part_key','brand_key']) is distinct from (to_jsonb(old) - array['superseded_at','superseded_by','share_requested','make_key','model_key','part_key','brand_key']) then raise exception 'Reference records are corrected by adding a new version' using errcode = '23514'; end if;
    if old.superseded_at is not null and new.superseded_at is distinct from old.superseded_at then raise exception 'Already replaced' using errcode = '23514'; end if;
    return new;
  end if;
  if auth.uid() is not null then new.created_by := auth.uid(); new.created_at := now(); end if;
  new.superseded_at := null; new.superseded_by := null; new.verified_by := null; new.verified_at := null;
  if new.status = 'verified' then
    if auth.uid() is not null and not public.vi_can_verify() then raise exception 'Only an owner, manager or shop foreman can mark this verified' using errcode = '42501'; end if;
    if new.source_type = 'historical' then raise exception 'A part used before is not proof that it fits' using errcode = '23514'; end if;
    if length(btrim(coalesce(new.source_ref,''))) < 3 then raise exception 'Verified needs a source' using errcode = '23514'; end if;
    if tg_table_name <> 'filter_crossrefs' then if (to_jsonb(new)->>'engine') is null and not (to_jsonb(new)->>'all_engines')::boolean then raise exception 'Verified needs an engine, or a tick for all engines' using errcode = '23514'; end if; end if;
    new.verified_by := auth.uid(); new.verified_at := now();
  end if;
  return new;
end $$;
create trigger vi_guard before insert or update on public.service_specs for each row execute function public.vi_guard();
create trigger vi_guard before insert or update on public.filter_fitments for each row execute function public.vi_guard();
create trigger vi_guard before insert or update on public.filter_crossrefs for each row execute function public.vi_guard();

do $$ declare t text; begin
  foreach t in array array['vehicle_makes','vehicle_models','vehicle_model_years','vehicle_model_fetches','vehicle_configs','vin_decodes','vehicle_details','service_specs','filter_fitments','filter_crossrefs','shop_filter_settings','vehicle_lookups'] loop
    execute format('alter table public.%I enable row level security', t); execute format('revoke all on public.%I from public, anon, authenticated', t); execute format('grant select, insert, update, delete on public.%I to service_role', t);
  end loop;
  foreach t in array array['vehicle_makes','vehicle_models','vehicle_model_years','vehicle_model_fetches','vehicle_configs'] loop
    execute format('grant select on public.%I to authenticated', t); execute format('create policy ref_read on public.%I for select to authenticated using (true)', t);
  end loop;
  foreach t in array array['service_specs','filter_fitments','filter_crossrefs'] loop
    execute format('grant select, insert on public.%I to authenticated', t); execute format('grant update (superseded_at, superseded_by%s) on public.%I to authenticated', case when t='filter_crossrefs' then '' else ', share_requested' end, t);
    execute format('create policy own_or_shared on public.%I for select to authenticated using (shop_id = (select public.current_shop_id()) or (shop_id is null and (select public.current_shop_id()) is not null)%s)', t, case when t='filter_crossrefs' then '' else ' or (share_requested and (select public.is_platform_owner()))' end);
    execute format('create policy own_add on public.%I for insert to authenticated with check ((shop_id = (select public.current_shop_id()) and (select public.shop_can_write())) or (shop_id is null and (select public.is_platform_owner())))', t);
    execute format('create policy own_replace on public.%I for update to authenticated using ((shop_id = (select public.current_shop_id()) and (select public.vi_can_verify()) and (select public.shop_can_write())) or (shop_id is null and (select public.is_platform_owner()))) with check (shop_id = (select public.current_shop_id()) or (shop_id is null and (select public.is_platform_owner())))', t);
  end loop;
end $$;
grant select, insert, update on public.vehicle_details to authenticated;
create policy own on public.vehicle_details for select to authenticated using (shop_id = (select public.current_shop_id()));
create policy own_add on public.vehicle_details for insert to authenticated with check (shop_id = (select public.current_shop_id()) and (select public.shop_can_write()));
create policy own_edit on public.vehicle_details for update to authenticated using (shop_id = (select public.current_shop_id()) and (select public.shop_can_write())) with check (shop_id = (select public.current_shop_id()));
grant select, insert, update on public.shop_filter_settings to authenticated;
create policy own on public.shop_filter_settings for select to authenticated using (shop_id = (select public.current_shop_id()));
create policy own_add on public.shop_filter_settings for insert to authenticated with check (shop_id = (select public.current_shop_id()) and (select public.vi_can_manage()) and (select public.shop_can_write()));
create policy own_edit on public.shop_filter_settings for update to authenticated using (shop_id = (select public.current_shop_id()) and (select public.vi_can_manage()) and (select public.shop_can_write())) with check (shop_id = (select public.current_shop_id()));

-- Save one record; when it corrects an older one, the old one is kept and marked replaced. Runs with the caller's own rights.
create function public.vi_save(p_table text, p_row jsonb, p_replaces uuid default null) returns uuid language plpgsql set search_path = '' as $$
declare nid uuid; n int; cols text; sid uuid := public.current_shop_id(); r jsonb := p_row - 'id' - 'shop_id' - 'created_by' - 'verified_by' - 'superseded_at' - 'superseded_by';
begin
  if p_table not in ('service_specs','filter_fitments','filter_crossrefs') then raise exception 'Unknown table' using errcode = '22023'; end if;
  if sid is null then raise exception 'No shop' using errcode = '42501'; end if;
  r := r || jsonb_build_object('shop_id', case when (p_row->>'shared')::boolean then null else sid end) - 'shared';
  select string_agg(quote_ident(k), ',') into cols from jsonb_object_keys(r) k;
  execute format('insert into public.%I (%s) select %s from jsonb_populate_record(null::public.%I, $1) returning id', p_table, cols, cols, p_table) into nid using r;
  if p_replaces is not null then
    execute format('update public.%I set superseded_at = now(), superseded_by = $1 where id = $2 and superseded_at is null', p_table) using nid, p_replaces;
    get diagnostics n = row_count; if n <> 1 then raise exception 'That record cannot be replaced by you' using errcode = '42501'; end if;
  end if;
  return nid;
end $$;

create function public.vi_lookup_allowed(p_kind text) returns boolean language plpgsql security definer set search_path = '' as $$
declare u uuid := auth.uid(); s uuid := public.current_shop_id(); a int; b int;
begin
  if u is null or s is null or p_kind not in ('vin','plate_shop') then return false; end if;
  select count(*) filter (where created_at > now() - interval '10 minutes'), count(*) into a, b from public.vehicle_lookups where user_id = u and kind = p_kind and created_at > now() - interval '1 day';
  if a >= 60 or b >= 600 then return false; end if;
  insert into public.vehicle_lookups (shop_id, user_id, kind) values (s, u, p_kind);
  return true;
end $$;
-- Finds the caller's own vehicles by VIN or plate, ignoring spaces and dashes. Runs with the caller's own rights: other shops' vehicles are invisible to it.
create function public.vi_find_vehicles(p_vin text, p_plate text) returns table (id uuid) language sql stable set search_path = '' as $$
  select v.id from public.vehicles v where v.shop_id = (select public.current_shop_id()) and v.archived_at is null and (
    (length(public.vi_key(p_vin)) = 17 and public.vi_key(v.vin) = public.vi_key(p_vin)) or
    (length(public.vi_key(p_plate)) >= 2 and (public.vi_key(v.license_plate) = public.vi_key(p_plate) or exists (select 1 from jsonb_array_elements(case when jsonb_typeof(v.plate_history) = 'array' then v.plate_history else '[]'::jsonb end) h where public.vi_key(h->>'plate') = public.vi_key(p_plate))))) limit 25 $$;
revoke all on function public.vi_find_vehicles(text,text) from public, anon; grant execute on function public.vi_find_vehicles(text,text) to authenticated, service_role;
revoke all on function public.vi_key(text), public.vi_can_verify(), public.vi_can_manage(), public.vi_guard(), public.vi_save(text,jsonb,uuid), public.vi_lookup_allowed(text) from public, anon;
grant execute on function public.vi_key(text), public.vi_can_verify(), public.vi_can_manage(), public.vi_save(text,jsonb,uuid), public.vi_lookup_allowed(text) to authenticated, service_role;
