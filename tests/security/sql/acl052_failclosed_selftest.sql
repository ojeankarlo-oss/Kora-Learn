-- KORA 052 QA — fail-closed self-test. Disposable PostgreSQL only.
-- A QA-only role holds TRUNCATE on public.titulos and is granted to
-- authenticated. 052 does not revoke from arbitrary roles, so its P1
-- postcondition must abort. The whole transaction is rolled back by the
-- error (ON_ERROR_STOP); the caller then verifies that nothing persisted.
\set ON_ERROR_STOP on
begin;
create role qa_acl052_p1_holder nologin;
grant truncate on public.titulos to qa_acl052_p1_holder;
grant qa_acl052_p1_holder to authenticated;
\i supabase/migrations/052_kora_platform_least_privilege_table_acl.sql
commit;
