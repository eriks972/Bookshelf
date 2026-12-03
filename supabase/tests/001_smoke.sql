-- Run in SQL Editor after migration. Read-only checks; expected values all true.
select public.bookcase_health() = 'bookcase-schema-v1' as health_ok;
select c.relname, c.relrowsecurity as rls_enabled,
 not has_table_privilege('anon', c.oid, 'SELECT') as anonymous_read_blocked,
 has_table_privilege('authenticated', c.oid, 'SELECT') as authenticated_read_granted,
 not (has_table_privilege('authenticated', c.oid, 'INSERT') or has_table_privilege('authenticated', c.oid, 'UPDATE') or has_table_privilege('authenticated', c.oid, 'DELETE')) as direct_writes_blocked
from pg_class c join pg_namespace n on n.oid=c.relnamespace
where n.nspname='public' and c.relname in ('books','users','shelves') order by c.relname;
select has_function_privilege('anon','public.bookcase_health()','EXECUTE') as anonymous_health_allowed;
-- These checks do not prove cross-account isolation; test with real JWTs in Phase 4.1.
