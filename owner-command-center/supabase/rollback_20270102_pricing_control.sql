-- Undo 20270102 / 20270103 WITHOUT deleting anything: no DROP, DELETE or TRUNCATE. Put the previous site code back first, then run this.
-- It restores the four replaced functions exactly as saved, switches the new checks off and reopens the old access. New tables and columns stay, unused, with their data.
begin;
do $$ declare d text; n int := 0; begin for d in select definition from public.pricing_function_backup loop execute d; n := n + 1; end loop; if n <> 4 then raise exception 'Expected 4 saved functions, found %', n; end if; end $$;
alter table public.shop_records disable trigger price_settings_audit; alter table public.inventory_items disable trigger price_inventory_audit;
alter table public.retail_sale_lines disable trigger price_retail_check; alter table public.retail_sales disable trigger price_retail_check; alter table public.retail_refunds disable trigger price_retail_check;
alter table public.invoice_line_items disable trigger invoice_lines_frozen; alter table public.invoices disable trigger invoice_void_check;
alter table public.job_line_items disable trigger line_keep_history; alter table public.invoice_line_items disable trigger line_keep_history;
update public.staff_sessions set ended_at = now() where ended_at is null;
revoke execute on function public.staff_start(text,text), public.staff_end(text), public.job_items_save(uuid,jsonb,int), public.invoice_take_job(uuid,uuid,numeric,boolean,boolean), public.invoice_items_save(uuid,jsonb) from authenticated;
grant insert, update, delete on public.job_line_items to authenticated; grant update on public.invoice_line_items to authenticated;
grant select on public.inventory_items, public.retail_sale_lines to authenticated;
commit;
