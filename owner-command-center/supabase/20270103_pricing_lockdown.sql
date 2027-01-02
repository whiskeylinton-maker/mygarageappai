-- Run AFTER the new code is live. Closes the direct routes the old code used: job lines are written only through job_items_save, invoice line edits only through the
-- checked functions, and purchase costs are readable only through functions that check the permission.
revoke insert, update, delete on public.job_line_items from authenticated;
revoke update on public.invoice_line_items from authenticated;
do $$ declare t text; begin foreach t in array array['inventory_items.cost','retail_sale_lines.unit_cost_cents'] loop
  execute format('revoke select on public.%I from authenticated', split_part(t,'.',1));
  execute format('grant select (%s) on public.%I to authenticated', (select string_agg(quote_ident(column_name), ', ') from information_schema.columns where table_schema = 'public' and table_name = split_part(t,'.',1) and column_name <> split_part(t,'.',2)), split_part(t,'.',1)); end loop; end $$;
