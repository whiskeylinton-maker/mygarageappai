select md5(string_agg(x,'|' order by x)) from (
 select 'f'||p.oid::regprocedure::text||md5(p.prosrc)||coalesce(p.proacl::text,'') x from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in('public','auth') and p.proname not in('web_track','owner_web_live','owner_web_analytics')
 union all select 'p'||tablename||policyname||coalesce(qual,'')||coalesce(with_check,'') from pg_policies
 union all select 'c'||conrelid::regclass::text||conname||pg_get_constraintdef(oid) from pg_constraint where conrelid<>0 and conrelid::regclass::text !~ 'web_'
 union all select 'a'||c.relname||a.attname||format_type(a.atttypid,a.atttypmod)||c.relrowsecurity||coalesce(c.relacl::text,'') from pg_attribute a join pg_class c on c.oid=a.attrelid join pg_namespace n on n.oid=c.relnamespace where n.nspname in('public','auth') and c.relkind='r' and a.attnum>0 and c.relname not like 'web\_%'
 union all select 't'||pg_get_triggerdef(oid) from pg_trigger where not tgisinternal) q;
