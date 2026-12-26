set timezone='UTC';
select jsonb_object_agg(t,f) from (select tablename t,(xpath('/row/x/text()',query_to_xml(format('select count(*)||'':''||coalesce(md5(string_agg(h,'''' order by h)),''empty'') as x from (select md5(to_jsonb(t)::text) h from public.%I t) q',tablename),true,true,'')))[1]::text f from pg_tables where schemaname='public' and tablename not like 'web\_%') q;
