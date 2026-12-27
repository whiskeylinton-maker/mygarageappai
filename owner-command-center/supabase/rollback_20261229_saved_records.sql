-- Removes ONLY what 20261229_saved_records.sql created, including every record saved in it. Export the table first if it holds real data.
drop function if exists public.shop_records_save(jsonb);
drop table if exists public.shop_records;
