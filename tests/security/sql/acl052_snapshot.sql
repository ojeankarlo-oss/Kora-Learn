-- KORA 052 QA — ACL snapshot taken BEFORE migration 052.
-- Disposable PostgreSQL only. Runs as the migration actor after 001–051.
-- Captures every ACL that 052 could touch so acl052_qa.sql can prove that
-- 052 removes only TRUNCATE/TRIGGER/REFERENCES from PUBLIC/anon/authenticated.
\set ON_ERROR_STOP on

drop schema if exists qa_acl052_snapshot cascade;
create schema qa_acl052_snapshot;

create table qa_acl052_snapshot.rel as
select c.oid::regclass::text as rel, c.relkind::text as relkind,
       pg_get_userbyid(c.relowner) as owner
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind in ('r','p','v','m','f','S');

create table qa_acl052_snapshot.relacl as
select c.oid::regclass::text as rel,
       case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end as grantee,
       pg_get_userbyid(a.grantor) as grantor, a.privilege_type, a.is_grantable
from pg_class c join pg_namespace n on n.oid = c.relnamespace
cross join lateral aclexplode(coalesce(c.relacl,
  acldefault(case when c.relkind = 'S' then 's' else 'r' end::"char", c.relowner))) a
where n.nspname = 'public' and c.relkind in ('r','p','v','m','f','S');

create table qa_acl052_snapshot.proacl as
select p.oid::regprocedure::text as proc,
       case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end as grantee,
       pg_get_userbyid(a.grantor) as grantor, a.privilege_type, a.is_grantable
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
cross join lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
where n.nspname = 'public';

create table qa_acl052_snapshot.defacl as
select pg_get_userbyid(d.defaclrole) as owner_role,
       coalesce(n.nspname, '<global>') as nsp, d.defaclobjtype::text as objtype,
       case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end as grantee,
       a.privilege_type, a.is_grantable
from pg_default_acl d left join pg_namespace n on n.oid = d.defaclnamespace
cross join lateral aclexplode(d.defaclacl) a;

create table qa_acl052_snapshot.members as
select pg_get_userbyid(roleid) as role_name, pg_get_userbyid(member) as member_name, admin_option
from pg_auth_members;

select 'ACL052_SNAPSHOT: CAPTURED' as status,
  (select count(*) from qa_acl052_snapshot.rel) as relations,
  (select count(*) from qa_acl052_snapshot.relacl) as rel_acl_entries,
  (select count(*) from qa_acl052_snapshot.relacl
     where grantee in ('anon','authenticated','PUBLIC')
       and privilege_type in ('TRUNCATE','TRIGGER','REFERENCES')) as open_entries_before_052;
