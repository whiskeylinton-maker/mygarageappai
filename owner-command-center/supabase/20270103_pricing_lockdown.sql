-- Run AFTER the new code is live. Closes the direct routes the old code used: job lines are written only through job_items_save, invoice line edits only through the
-- checked functions, and purchase costs are readable only through functions that check the permission.
revoke insert, update, delete on public.job_line_items from authenticated;
revoke update on public.invoice_line_items from authenticated;
do $$ declare t text; begin foreach t in array array['inventory_items.cost','retail_sale_lines.unit_cost_cents'] loop
  execute format('revoke select on public.%I from authenticated', split_part(t,'.',1));
  execute format('grant select (%s) on public.%I to authenticated', (select string_agg(quote_ident(column_name), ', ') from information_schema.columns where table_schema = 'public' and table_name = split_part(t,'.',1) and column_name <> split_part(t,'.',2)), split_part(t,'.',1)); end loop; end $$;

-- Two people changing one job at the same moment: the refusal used code 40001, which the Supabase API layer repeats forever instead of passing on. PT409 is passed on once, as "conflict".
-- Only the code inside this one function changes. No rows are read or written.
do $$ declare d text := pg_get_functiondef('public.job_items_save(uuid,jsonb,integer)'::regprocedure); n text; begin
  n := replace(d, $a$errcode = '40001'$a$, $a$errcode = 'PT409'$a$); if n = d then raise exception 'job_items_save changed'; end if; execute n; end $$;
