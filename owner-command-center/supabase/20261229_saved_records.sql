-- DriveMetrik Release 1: saves the screens that only lived in the browser (team, time clock, pay log, estimates, inspections, job photos, follow-ups,
-- fleet accounts and bills, parts requests, purchase orders, shop settings). ADDITIVE ONLY: one new table and one new function. No existing table is changed.
-- Reads follow row security. Writes go only through shop_records_save, which checks the shop, the role, the plan and the version of every record.
create table public.shop_records (
  shop_id uuid not null references public.shops(id) on delete cascade,
  kind text not null check (kind in ('employees','timeclock','commissionLog','activityLog','estimates','followUps','fleets','fleetVehicles','fleetInvoices','fleetEmailLog','partsRequests','purchaseOrders','jobExtras','photos','settings')),
  id text not null check (id ~ '^[A-Za-z0-9_.:-]{1,80}$'),
  data jsonb not null check (jsonb_typeof(data) = 'object' and length(data::text) <= 900000),
  rev int not null default 1, archived_at timestamptz, created_by uuid not null, updated_by uuid not null,
  created_at timestamptz not null default clock_timestamp(), updated_at timestamptz not null default clock_timestamp(),
  primary key (shop_id, kind, id));
create index shop_records_changed on public.shop_records (shop_id, updated_at);
comment on table public.shop_records is 'Saved shop records that have no dedicated table. Deleting in the app archives; nothing is erased.';
alter table public.shop_records enable row level security;
revoke all on public.shop_records from public, anon, authenticated;
grant select on public.shop_records to authenticated;
grant select, insert, update, delete on public.shop_records to service_role;
-- Pay rates, PINs, hours and staff activity: owner, manager and accountant logins only.
create policy own_shop_read on public.shop_records for select to authenticated using (
  shop_id = (select public.current_shop_id()) and (kind not in ('employees','timeclock','commissionLog','activityLog')
    or (select public.current_shop_role())::text = any (array['shop_owner','manager','platform_owner','accountant'])));

-- Saves up to 100 records. Each answer is saved, or conflict with the version already stored, so one device can never silently overwrite another.
create function public.shop_records_save(p jsonb) returns jsonb language plpgsql security definer set search_path to '' as $$
declare s uuid := public.current_shop_id(); r text := public.current_shop_role()::text; x jsonb; o public.shop_records; k text; i text; arch boolean; res jsonb := '[]';
begin
  if s is null or r is null then raise exception 'Not permitted' using errcode = '42501'; end if;
  if not public.shop_can_write() then raise exception 'This account is read-only until a plan is active.' using errcode = '42501'; end if;
  if jsonb_typeof(p) is distinct from 'array' or jsonb_array_length(p) not between 1 and 100 then raise exception 'Send 1 to 100 records.' using errcode = '22023'; end if;
  for x in select v from jsonb_array_elements(p) v order by v->>'kind', v->>'id' loop   -- fixed order: two devices saving at once cannot deadlock
    k := x->>'kind'; i := x->>'id'; arch := coalesce((x->>'archived')::boolean, false);
    if k is null or i is null or jsonb_typeof(x->'data') is distinct from 'object' then raise exception 'Invalid record.' using errcode = '22023'; end if;
    if k in ('employees','timeclock','commissionLog','activityLog') and not r = any (array['shop_owner','manager','platform_owner'])
      or k = 'settings' and not r = any (array['shop_owner','manager','platform_owner'])
      or r = 'accountant' then raise exception 'Only the owner or a manager can change this.' using errcode = '42501'; end if;
    insert into public.shop_records (shop_id, kind, id, data, archived_at, created_by, updated_by)
      values (s, k, i, x->'data', case when arch then now() end, auth.uid(), auth.uid()) on conflict do nothing returning * into o;
    if not found then
      select * into o from public.shop_records where shop_id = s and kind = k and id = i for update;
      if o.data = x->'data' and (o.archived_at is not null) = arch then null;   -- the same save sent twice
      elsif o.rev = coalesce((x->>'rev')::int, 0) then
        update public.shop_records set data = x->'data', rev = rev + 1, archived_at = case when arch then coalesce(archived_at, now()) end, updated_by = auth.uid(), updated_at = clock_timestamp()
          where shop_id = s and kind = k and id = i returning * into o;
      else
        res := res || jsonb_build_object('kind', k, 'id', i, 'conflict', true, 'rev', o.rev, 'archived', o.archived_at is not null, 'data', o.data); continue;
      end if;
    end if;
    res := res || jsonb_build_object('kind', k, 'id', i, 'rev', o.rev);
  end loop;
  return res;
end $$;
revoke all on function public.shop_records_save(jsonb) from public, anon;
grant execute on function public.shop_records_save(jsonb) to authenticated;
