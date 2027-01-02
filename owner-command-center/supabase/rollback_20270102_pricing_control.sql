-- Undo 20270102 / 20270103. Run the OLD site code first. Keeps every job, invoice and price: only the extra detail, costs, history and PIN sessions go away.
-- Export price_changes, job_line_costs and invoice_costs first if you want to keep them.
begin;
grant insert, update, delete on public.job_line_items to authenticated; grant update on public.invoice_line_items to authenticated;
grant select on public.inventory_items, public.retail_sale_lines to authenticated;
drop trigger if exists price_settings_audit on public.shop_records; drop trigger if exists price_inventory_audit on public.inventory_items;
drop trigger if exists price_retail_check on public.retail_sale_lines; drop trigger if exists price_retail_check on public.retail_sales; drop trigger if exists price_retail_check on public.retail_refunds;
drop trigger if exists invoice_lines_frozen on public.invoice_line_items; drop trigger if exists invoice_void_check on public.invoices;
drop policy if exists own_clock_read on public.shop_records;
create or replace function public.current_shop_role() returns public.shop_role language sql stable security definer set search_path to '' as $$
  select e.role from public.employees e where e.user_id = auth.uid() and e.active and e.shop_id is not null $$;
do $$ declare d text; n text; begin
  d := pg_get_functiondef('public.is_platform_owner()'::regprocedure); execute replace(d, 'not public.in_staff_session() and ', '');
  d := pg_get_functiondef('public.dm_checkout_job(uuid,jsonb,numeric,boolean)'::regprocedure);
  n := regexp_replace(d, '      if inv\.customer_id <> j\.customer_id or inv\.vehicle_id <> j\.vehicle_id then (raise exception .*?;) end if;\s+perform public\.invoice_take_job\(inv\.id[^;]*;', '      \1'); n := regexp_replace(n, '  perform public\.invoice_take_job\(iid[^;]*;\n', ''); if n like '%invoice_take_job%' then raise exception 'review dm_checkout_job'; end if; execute n;
  d := pg_get_functiondef('public.shop_records_save(jsonb)'::regprocedure);
  n := regexp_replace(d, '\n        and not \(coalesce\(k = ''timeclock''.*?false\)\)\n', E'\n'); n := regexp_replace(n, 'or k = ''settings'' and not \(case .*? end\)\n', E'or k = ''settings'' and not r = any (array[''shop_owner'',''manager'',''platform_owner''])\n'); if n like '%staff_employee%' or n like '%shop_can%(%default_price%' then raise exception 'review shop_records_save'; end if; execute n; end $$;
drop policy if exists own_shop_read on public.job_line_costs; drop policy if exists own_shop_read on public.invoice_costs; drop policy if exists own_shop_read on public.price_changes;
drop function if exists public.invoice_items_save(uuid,jsonb), public.invoice_take_job(uuid,uuid,numeric,boolean,boolean), public.invoice_open(uuid,uuid), public.invoice_lines_frozen(), public.invoice_void_check(), public.job_items_save(uuid,jsonb,int), public.job_costs(), public.inventory_costs(),
  public.price_lines(uuid,text,text,jsonb,jsonb), public.price_settings_audit(), public.price_inventory_audit(), public.price_retail_check(), public.price_log(uuid,text,text,text,text,text,text,text), public.shop_my_perms(), public.shop_can(text), public.shop_perm_default(text,text),
  public.staff_start(text,text), public.staff_end(text), public.staff_pin_bad(uuid,text), public.staff_pin_wait(uuid,text), public.staff_list(), public.staff_employee(), public.in_staff_session(), public.auth_session_id();
drop table if exists public.price_changes, public.job_line_costs, public.invoice_costs, public.staff_sessions, public.staff_pin_tries;
alter table public.job_line_items drop column if exists detail, drop column if exists position; alter table public.invoice_line_items drop column if exists detail, drop column if exists position; alter table public.jobs drop column if exists items_rev;
commit;
