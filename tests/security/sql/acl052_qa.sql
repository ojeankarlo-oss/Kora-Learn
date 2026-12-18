-- KORA 052 QA — least-privilege table ACL (R54 #61 Payments, #62 Platform).
-- Disposable PostgreSQL only. Runs as the migration actor in ONE psql session,
-- after acl052_snapshot.sql (taken before 052) and after 052 itself.
--
-- Evidence classes (each row records domain, effective actor, relation,
-- operation, expected, observed, SQLSTATE and message):
--   CAT   catalog: has_table_privilege for anon/authenticated x every public
--         relation x TRUNCATE/TRIGGER/REFERENCES (includes PUBLIC and inherited)
--   MEM   roles reachable from anon/authenticated with SET ROLE (MEMBER)
--   ACL   named grants (aclexplode) to PUBLIC/anon/authenticated
--   BEH   behaviour: the operation is really attempted as the actor. DENY is
--         accepted ONLY for SQLSTATE 42501 with the exact message
--         "permission denied for table <relation>" after a prerequisite
--         control proved the same actor can do the operation on its own
--         QA object. Any other error is INCONCLUSIVE and fails the gate.
--   POS   authorized operations still work (SELECT where granted)
--   PRE   preservation versus the pre-052 snapshot (nothing else changed)
--   DEF   default privileges: a table created after 052 by the migration actor
--   REP   the pre-052 snapshot reproduced the audited open findings
--   RES   documented residual (counted separately, never as PASS)
-- Harness self-tests (the probes can observe ALLOW and reject unrelated
-- errors) are archived in acl_selftests, outside the normal results.
\set ON_ERROR_STOP on

reset role;
select set_config('kora.qa.actor', current_user, false) as qa_actor;

create temp table acl_results (
  id text primary key, class text not null, domain text not null,
  actor text not null, relation text not null, operation text not null,
  expected text not null, observed text not null,
  result text not null check (result in ('PASS','FAIL','RESIDUAL')),
  sqlstate text not null default '', detail text not null default ''
);
create temp table acl_selftests (
  id text primary key, expected text not null, observed text not null,
  result text not null, sqlstate text not null default '', detail text not null default ''
);

create function pg_temp.acl_domain(p_rel text) returns text language sql immutable as $$
  select case
    when p_rel like 'qa\_acl052\_%' then 'FUTURE'
    when p_rel in ('tenants','unidades','cursos','disciplinas','turmas','usuarios','matriculas',
      'professores_turmas','atribuicoes_academicas_professor','registros_aula','presencas',
      'materiais_professor','avisos_turma','questoes','avaliacoes','avaliacao_questoes',
      'avaliacao_tentativas','avaliacao_respostas') then 'SCHOOL_CORE'
    when p_rel in ('payments','webhook_events','refunds','chargebacks','payment_intents',
      'payment_attempts','provider_accounts','provider_transactions','subscriptions',
      'billing_accounts','billing_customers','billing_events','invoices','invoice_items',
      'reconciliation_events','pix_cobrancas','pix_eventos','titulos','whatsapp_templates',
      'automations') or p_rel like 'payment\_api\_%' then 'PAYMENTS'
    else 'PLATFORM' end
$$;

create function pg_temp.acl_record(
  p_id text, p_class text, p_domain text, p_actor text, p_rel text, p_op text,
  p_expected text, p_observed text, p_sqlstate text default '', p_detail text default ''
) returns void language sql as $$
  insert into acl_results values (p_id, p_class, p_domain, p_actor, p_rel, p_op,
    p_expected, p_observed,
    case when p_expected = 'RESIDUAL' and p_observed = 'RESIDUAL' then 'RESIDUAL'
         when p_expected = p_observed then 'PASS' else 'FAIL' end,
    coalesce(p_sqlstate,''), coalesce(p_detail,''));
$$;

-- Behavioural probe. p_prereq runs first as the same actor on its own QA
-- objects and must succeed; then p_sql targets the protected relation.
-- Everything runs in a subtransaction that is always rolled back.
create function pg_temp.acl_attempt(
  p_actor text, p_rel text, p_prereq text, p_sql text,
  out observed text, out err_state text, out err_message text
) language plpgsql as $$
declare
  v_prereq_ok boolean := false;
begin
  observed := 'INCONCLUSIVE'; err_state := ''; err_message := '';
  begin
    execute format('set local role %I', p_actor);
    if p_prereq is not null then execute p_prereq; end if;
    v_prereq_ok := true;
    execute p_sql;
    observed := 'ALLOW';
    raise exception using message = '__QA_ACL052_ROLLBACK__';
  exception when others then
    get stacked diagnostics err_state = returned_sqlstate, err_message = message_text;
    if err_message = '__QA_ACL052_ROLLBACK__' then
      err_state := ''; err_message := '';
    elsif not v_prereq_ok then
      observed := 'PREREQ_FAILED';
    elsif err_state = '42501' and err_message = format('permission denied for table %s', p_rel) then
      observed := 'DENY';
    else
      observed := 'INCONCLUSIVE';
    end if;
  end;
  reset role;
end $$;

create function pg_temp.acl_probe(
  p_id text, p_class text, p_actor text, p_rel text, p_op text, p_expected text,
  p_prereq text, p_sql text, p_state_sql text default null
) returns void language plpgsql as $$
declare
  r record; v_before text; v_after text; v_observed text;
begin
  if p_state_sql is not null then execute p_state_sql into v_before; end if;
  select * into r from pg_temp.acl_attempt(p_actor, p_rel, p_prereq, p_sql);
  v_observed := r.observed;
  if p_state_sql is not null then
    execute p_state_sql into v_after;
    if v_before is distinct from v_after then v_observed := 'STATE_CHANGED'; end if;
  end if;
  perform pg_temp.acl_record(p_id, p_class, pg_temp.acl_domain(p_rel), p_actor, p_rel, p_op,
    p_expected, v_observed, r.err_state, 'message=' || r.err_message);
end $$;

-- QA-only probe schema: lets anon/authenticated create their own function and
-- tables so TRIGGER/REFERENCES can be attempted. It never grants anything on
-- schema public and is dropped (and verified gone) at the end.
drop schema if exists qa_acl052_probe cascade;
create schema qa_acl052_probe;
grant usage, create on schema qa_acl052_probe to anon, authenticated;

\set prereq_truncate 'create table qa_acl052_probe.own_t(id int); truncate table qa_acl052_probe.own_t'
\set prereq_trigger 'create function qa_acl052_probe.noop() returns trigger language plpgsql as $f$ begin return new; end $f$; create table qa_acl052_probe.own_g(id int); create trigger own_g_t before insert on qa_acl052_probe.own_g for each row execute function qa_acl052_probe.noop()'
\set prereq_references 'create table qa_acl052_probe.own_pk(id int primary key); create table qa_acl052_probe.own_fk(id int references qa_acl052_probe.own_pk(id))'
select set_config('kora.qa.prereq_truncate', :'prereq_truncate', false) as p1,
       set_config('kora.qa.prereq_trigger', :'prereq_trigger', false) as p2,
       set_config('kora.qa.prereq_references', :'prereq_references', false) as p3 \gset

-- ---------------------------------------------------------------------------
-- REP: the pre-052 snapshot reproduces the audited findings.
-- ---------------------------------------------------------------------------
select pg_temp.acl_record('REP-R54-61-PAYMENTS-OPEN-BEFORE-052','REP','PAYMENTS','authenticated',
  'payments,webhook_events,payment_api_audit,titulos,pix_cobrancas,pix_eventos','TRUNCATE',
  'OPEN', case when (select count(distinct rel) from qa_acl052_snapshot.relacl
     where grantee='authenticated' and privilege_type='TRUNCATE'
       and rel in ('payments','webhook_events','payment_api_audit','titulos','pix_cobrancas','pix_eventos')) = 6
  then 'OPEN' else 'NOT_REPRODUCED' end);
select pg_temp.acl_record('REP-R54-62-PLATFORM-OPEN-BEFORE-052','REP','PLATFORM','anon',
  'community_posts','TRUNCATE',
  'OPEN', case when exists (select 1 from qa_acl052_snapshot.relacl
     where grantee='anon' and privilege_type='TRUNCATE' and rel='community_posts')
  then 'OPEN' else 'NOT_REPRODUCED' end);

-- ---------------------------------------------------------------------------
-- CAT: full catalog matrix.
-- ---------------------------------------------------------------------------
select pg_temp.acl_record(
  format('CAT:%s:%s:%s', actor, c.relname, priv), 'CAT', pg_temp.acl_domain(c.relname),
  actor, c.relname, priv, 'DENY',
  case when has_table_privilege(actor, c.oid, priv) then 'ALLOW' else 'DENY' end,
  '', 'relkind=' || c.relkind::text)
from pg_class c join pg_namespace n on n.oid = c.relnamespace
cross join unnest(array['anon','authenticated']) actor
cross join unnest(array['TRUNCATE','TRIGGER','REFERENCES']) priv
where n.nspname = 'public' and c.relkind in ('r','p','v','m','f');

-- ACL: named grants and PUBLIC grantee.
select pg_temp.acl_record('ACL-NAMED-AND-PUBLIC-GRANTS','ACL','ALL','PUBLIC,anon,authenticated',
  'public.*','TRUNCATE,TRIGGER,REFERENCES','NONE',
  case when count(*) = 0 then 'NONE' else 'PRESENT' end, '',
  coalesce(string_agg(format('%s:%s:%s', c.relname,
    case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end, a.privilege_type), ', '), ''))
from pg_class c join pg_namespace n on n.oid = c.relnamespace
cross join lateral aclexplode(c.relacl) a
where n.nspname = 'public' and c.relkind in ('r','p','v','m','f')
  and a.grantee in (0, 'anon'::regrole, 'authenticated'::regrole)
  and a.privilege_type in ('TRUNCATE','TRIGGER','REFERENCES');

-- MEM: every role reachable from anon/authenticated through SET ROLE.
select pg_temp.acl_record('MEM-REACHABLE-ROLES','MEM','ALL','anon,authenticated','public.*',
  'TRUNCATE,TRIGGER,REFERENCES','NONE',
  case when count(*) = 0 then 'NONE' else 'PRESENT' end, '',
  'reachable=' || coalesce((select string_agg(distinct r2.rolname, ',') from pg_roles r2
     where r2.rolname not in ('anon','authenticated')
       and (pg_has_role('anon', r2.oid, 'MEMBER') or pg_has_role('authenticated', r2.oid, 'MEMBER'))), '<none>')
  || ' open=' || coalesce(string_agg(format('%s:%s:%s', r.rolname, c.relname, p.priv), ', '), ''))
from pg_roles r
cross join pg_class c join pg_namespace n on n.oid = c.relnamespace
cross join unnest(array['TRUNCATE','TRIGGER','REFERENCES']) p(priv)
where n.nspname = 'public' and c.relkind in ('r','p','v','m','f')
  and r.rolname not in ('anon','authenticated')
  and (pg_has_role('anon', r.oid, 'MEMBER') or pg_has_role('authenticated', r.oid, 'MEMBER'))
  and has_table_privilege(r.oid, c.oid, p.priv);

-- ---------------------------------------------------------------------------
-- BEH: real attempts on every public base table, per actor and operation.
-- ---------------------------------------------------------------------------
select pg_temp.acl_probe(format('BEH:%s:%s:TRUNCATE', a.actor, c.relname), 'BEH', a.actor,
  c.relname, 'TRUNCATE', 'DENY', current_setting('kora.qa.prereq_truncate'),
  format('truncate table public.%I', c.relname),
  format('select count(*)::text from public.%I', c.relname))
from pg_class c join pg_namespace n on n.oid = c.relnamespace
cross join unnest(array['anon','authenticated']) a(actor)
where n.nspname = 'public' and c.relkind in ('r','p')
order by c.relname, a.actor;

select pg_temp.acl_probe(format('BEH:%s:%s:TRIGGER', a.actor, c.relname), 'BEH', a.actor,
  c.relname, 'TRIGGER', 'DENY', current_setting('kora.qa.prereq_trigger'),
  format('create trigger qa_acl052_t before insert on public.%I for each row execute function qa_acl052_probe.noop()', c.relname))
from pg_class c join pg_namespace n on n.oid = c.relnamespace
cross join unnest(array['anon','authenticated']) a(actor)
where n.nspname = 'public' and c.relkind in ('r','p')
order by c.relname, a.actor;

select pg_temp.acl_probe(format('BEH:%s:%s:REFERENCES', a.actor, c.relname), 'BEH', a.actor,
  c.relname, 'REFERENCES', 'DENY', current_setting('kora.qa.prereq_references'),
  format('create table qa_acl052_probe.fk_probe(x %s references public.%I(%I))',
    format_type(att.atttypid, att.atttypmod), c.relname, att.attname))
from pg_class c join pg_namespace n on n.oid = c.relnamespace
join pg_constraint k on k.conrelid = c.oid and k.contype = 'p' and array_length(k.conkey, 1) = 1
join pg_attribute att on att.attrelid = c.oid and att.attnum = k.conkey[1]
cross join unnest(array['anon','authenticated']) a(actor)
where n.nspname = 'public' and c.relkind in ('r','p')
order by c.relname, a.actor;

-- The exact multi-table/CASCADE forms demonstrated by the audit.
select pg_temp.acl_probe('BEH-AUDIT:authenticated:payments:TRUNCATE-CASCADE','BEH','authenticated',
  'payments','TRUNCATE CASCADE','DENY',null,'truncate table public.payments cascade',
  'select count(*)::text from public.payments');
select pg_temp.acl_probe('BEH-AUDIT:anon:community_posts:TRUNCATE-CASCADE','BEH','anon',
  'community_posts','TRUNCATE CASCADE','DENY',null,'truncate table public.community_posts cascade',
  'select count(*)::text from public.community_posts');
select pg_temp.acl_probe('BEH-AUDIT:authenticated:titulos+pix:TRUNCATE','BEH','authenticated',
  'titulos','TRUNCATE titulos,pix_cobrancas,pix_eventos','DENY',null,
  'truncate table public.titulos, public.pix_cobrancas, public.pix_eventos',
  'select count(*)::text from public.titulos');

-- ---------------------------------------------------------------------------
-- POS: authorized operations still work (SELECT wherever it is granted).
-- ---------------------------------------------------------------------------
select pg_temp.acl_probe(format('POS:%s:%s:SELECT', a.actor, c.relname), 'POS', a.actor,
  c.relname, 'SELECT', 'ALLOW', null, format('select 1 from public.%I limit 0', c.relname))
from pg_class c join pg_namespace n on n.oid = c.relnamespace
cross join unnest(array['anon','authenticated']) a(actor)
where n.nspname = 'public' and c.relkind in ('r','p','v','m')
  and has_table_privilege(a.actor, c.oid, 'SELECT')
order by c.relname, a.actor;

-- ---------------------------------------------------------------------------
-- PRE: nothing but TRUNCATE/TRIGGER/REFERENCES of PUBLIC/anon/authenticated changed.
-- ---------------------------------------------------------------------------
create temp view acl_now_rel as
select c.oid::regclass::text as rel, c.relkind::text as relkind, pg_get_userbyid(c.relowner) as owner
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind in ('r','p','v','m','f','S');
create temp view acl_now_relacl as
select c.oid::regclass::text as rel,
  case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end as grantee,
  pg_get_userbyid(a.grantor) as grantor, a.privilege_type, a.is_grantable
from pg_class c join pg_namespace n on n.oid = c.relnamespace
cross join lateral aclexplode(coalesce(c.relacl,
  acldefault(case when c.relkind = 'S' then 's' else 'r' end::"char", c.relowner))) a
where n.nspname = 'public' and c.relkind in ('r','p','v','m','f','S');
create temp view acl_now_proacl as
select p.oid::regprocedure::text as proc,
  case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end as grantee,
  pg_get_userbyid(a.grantor) as grantor, a.privilege_type, a.is_grantable
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
cross join lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
where n.nspname = 'public';
create temp view acl_now_defacl as
select pg_get_userbyid(d.defaclrole) as owner_role, coalesce(n.nspname, '<global>') as nsp,
  d.defaclobjtype::text as objtype,
  case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end as grantee,
  a.privilege_type, a.is_grantable
from pg_default_acl d left join pg_namespace n on n.oid = d.defaclnamespace
cross join lateral aclexplode(d.defaclacl) a;

create function pg_temp.acl_symdiff(p_before text, p_after text) returns bigint language plpgsql as $$
declare v bigint;
begin
  execute format('select count(*) from ((%1$s except all %2$s) union all (%2$s except all %1$s)) x',
    p_before, p_after) into v;
  return v;
end $$;

select pg_temp.acl_record('PRE-RELATIONS-AND-OWNERS','PRE','ALL','*','public.*','inventory',
  '0', pg_temp.acl_symdiff('select * from qa_acl052_snapshot.rel', 'select * from acl_now_rel')::text);
select pg_temp.acl_record('PRE-OTHER-GRANTEES-INCL-SERVICE-ROLE','PRE','ALL','service_role,owners,others',
  'public.*','all privileges','0', pg_temp.acl_symdiff(
  $q$select * from qa_acl052_snapshot.relacl where grantee not in ('PUBLIC','anon','authenticated')$q$,
  $q$select * from acl_now_relacl where grantee not in ('PUBLIC','anon','authenticated')$q$)::text);
select pg_temp.acl_record('PRE-APP-ROLES-ONLY-TTR-REMOVED','PRE','ALL','PUBLIC,anon,authenticated',
  'public.*','SELECT,INSERT,UPDATE,DELETE,USAGE kept','0', pg_temp.acl_symdiff(
  $q$select * from qa_acl052_snapshot.relacl where grantee in ('PUBLIC','anon','authenticated')
       and privilege_type not in ('TRUNCATE','TRIGGER','REFERENCES')$q$,
  $q$select * from acl_now_relacl where grantee in ('PUBLIC','anon','authenticated')$q$)::text);
select pg_temp.acl_record('PRE-FUNCTION-EXECUTE-ACL','PRE','ALL','*','public functions','EXECUTE',
  '0', pg_temp.acl_symdiff('select * from qa_acl052_snapshot.proacl', 'select * from acl_now_proacl')::text);
select pg_temp.acl_record('PRE-ROLE-MEMBERSHIPS','PRE','ALL','*','pg_auth_members','membership',
  '0', pg_temp.acl_symdiff('select * from qa_acl052_snapshot.members',
  'select pg_get_userbyid(roleid), pg_get_userbyid(member), admin_option from pg_auth_members')::text);
select pg_temp.acl_record('PRE-DEFAULT-ACL-ONLY-TTR-REMOVED','PRE','ALL','*','pg_default_acl','defaults',
  '0', pg_temp.acl_symdiff(
  $q$select * from qa_acl052_snapshot.defacl s
     where not (s.objtype = 'r' and s.grantee in ('PUBLIC','anon','authenticated')
       and s.privilege_type in ('TRUNCATE','TRIGGER','REFERENCES')
       and (s.nsp in ('public','<global>'))
       and not exists (select 1 from acl_now_defacl n where n.owner_role = s.owner_role and n.nsp = s.nsp
         and n.objtype = 'r' and n.grantee = s.grantee and n.privilege_type = s.privilege_type))$q$,
  'select * from acl_now_defacl')::text);
select pg_temp.acl_record('PRE-052-REMOVED-SOMETHING','PRE','ALL','PUBLIC,anon,authenticated','public.*',
  'TRUNCATE,TRIGGER,REFERENCES','REMOVED',
  case when (select count(*) from qa_acl052_snapshot.relacl where grantee in ('PUBLIC','anon','authenticated')
    and privilege_type in ('TRUNCATE','TRIGGER','REFERENCES')) > 0
   and (select count(*) from acl_now_relacl where grantee in ('PUBLIC','anon','authenticated')
    and privilege_type in ('TRUNCATE','TRIGGER','REFERENCES')) = 0 then 'REMOVED' else 'NOT_REMOVED' end);

-- ---------------------------------------------------------------------------
-- DEF: default privileges for a table created after 052 by the migration actor.
-- ---------------------------------------------------------------------------
create table public.qa_acl052_future (id integer primary key);

select pg_temp.acl_record(format('DEF:%s:qa_acl052_future:%s', actor, priv), 'DEF', 'FUTURE', actor,
  'qa_acl052_future', priv, 'DENY',
  case when has_table_privilege(actor, 'public.qa_acl052_future'::regclass, priv) then 'ALLOW' else 'DENY' end)
from unnest(array['anon','authenticated']) actor
cross join unnest(array['TRUNCATE','TRIGGER','REFERENCES']) priv;

-- The pre-052 defaults of the actor for SELECT/INSERT/UPDATE/DELETE and for
-- service_role must still apply to new tables (no over-revocation).
select pg_temp.acl_record(format('DEF-KEEP:%s:qa_acl052_future:%s', g.grantee, p.priv), 'DEF', 'FUTURE',
  g.grantee, 'qa_acl052_future', p.priv,
  case when exists (select 1 from qa_acl052_snapshot.defacl s
      where s.owner_role = current_setting('kora.qa.actor') and s.objtype = 'r'
        and s.nsp in ('public','<global>') and s.grantee = g.grantee and s.privilege_type = p.priv)
    then 'ALLOW' else 'DENY' end,
  case when has_table_privilege(g.grantee, 'public.qa_acl052_future'::regclass, p.priv) then 'ALLOW' else 'DENY' end)
from unnest(array['anon','authenticated','service_role']) g(grantee)
cross join unnest(array['SELECT','INSERT','UPDATE','DELETE']) p(priv)
where to_regrole(g.grantee) is not null;
select pg_temp.acl_record(format('DEF-KEEP:service_role:qa_acl052_future:%s', p.priv), 'DEF', 'FUTURE',
  'service_role', 'qa_acl052_future', p.priv,
  case when exists (select 1 from qa_acl052_snapshot.defacl s
      where s.owner_role = current_setting('kora.qa.actor') and s.objtype = 'r'
        and s.nsp in ('public','<global>') and s.grantee = 'service_role' and s.privilege_type = p.priv)
    then 'ALLOW' else 'DENY' end,
  case when has_table_privilege('service_role', 'public.qa_acl052_future'::regclass, p.priv) then 'ALLOW' else 'DENY' end)
from unnest(array['TRUNCATE','TRIGGER','REFERENCES']) p(priv)
where to_regrole('service_role') is not null;

select pg_temp.acl_probe(format('DEF-BEH:%s:qa_acl052_future:TRUNCATE', a), 'DEF', a, 'qa_acl052_future',
  'TRUNCATE', 'DENY', current_setting('kora.qa.prereq_truncate'), 'truncate table public.qa_acl052_future')
from unnest(array['anon','authenticated']) a;
select pg_temp.acl_probe(format('DEF-BEH:%s:qa_acl052_future:TRIGGER', a), 'DEF', a, 'qa_acl052_future',
  'TRIGGER', 'DENY', current_setting('kora.qa.prereq_trigger'),
  'create trigger qa_acl052_t before insert on public.qa_acl052_future for each row execute function qa_acl052_probe.noop()')
from unnest(array['anon','authenticated']) a;
select pg_temp.acl_probe(format('DEF-BEH:%s:qa_acl052_future:REFERENCES', a), 'DEF', a, 'qa_acl052_future',
  'REFERENCES', 'DENY', current_setting('kora.qa.prereq_references'),
  'create table qa_acl052_probe.fk_probe(x integer references public.qa_acl052_future(id))')
from unnest(array['anon','authenticated']) a;
drop table public.qa_acl052_future;

-- RES: default-ACL owners the migration actor cannot alter (platform-owned).
select pg_temp.acl_record(format('RES-DEFACL:%s:%s', d.owner_role, d.nsp), 'RES', 'FUTURE', d.owner_role,
  d.nsp, string_agg(distinct d.grantee || ':' || d.privilege_type, ','), 'RESIDUAL', 'RESIDUAL', '',
  'owner role not alterable by ' || current_setting('kora.qa.actor')
  || '; public relations owned by it=' || (select count(*) from pg_class c join pg_namespace n
       on n.oid = c.relnamespace where n.nspname = 'public' and c.relkind in ('r','p','v','m','f')
       and pg_get_userbyid(c.relowner) = d.owner_role))
from acl_now_defacl d
where d.objtype = 'r' and d.nsp in ('public','<global>')
  and d.grantee in ('PUBLIC','anon','authenticated') and d.privilege_type in ('TRUNCATE','TRIGGER','REFERENCES')
group by d.owner_role, d.nsp;
select pg_temp.acl_record('DEF-ACTOR-DEFAULTS-CLEAN','DEF','FUTURE',current_setting('kora.qa.actor'),
  'pg_default_acl','TRUNCATE,TRIGGER,REFERENCES','CLEAN',
  case when exists (select 1 from acl_now_defacl d where d.owner_role = current_setting('kora.qa.actor')
    and d.objtype = 'r' and d.nsp in ('public','<global>') and d.grantee in ('PUBLIC','anon','authenticated')
    and d.privilege_type in ('TRUNCATE','TRIGGER','REFERENCES')) then 'OPEN' else 'CLEAN' end);
select pg_temp.acl_record('RES-OWNERS-CREATE-NO-PUBLIC-OBJECTS','DEF','FUTURE','*','public.*','ownership',
  '0', count(*)::text, '', coalesce(string_agg(c.oid::regclass::text, ','), ''))
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind in ('r','p','v','m','f')
  and pg_get_userbyid(c.relowner) in (select d.owner_role from acl_now_defacl d
    where d.objtype = 'r' and d.nsp in ('public','<global>') and d.grantee in ('PUBLIC','anon','authenticated')
      and d.privilege_type in ('TRUNCATE','TRIGGER','REFERENCES'));

-- ---------------------------------------------------------------------------
-- Self-tests (archived separately): probes observe ALLOW and reject noise.
-- ---------------------------------------------------------------------------
create table public.qa_acl052_selftest (id integer primary key);
grant truncate, trigger, references on public.qa_acl052_selftest to authenticated;
do $st$
declare r record;
begin
  select * into r from pg_temp.acl_attempt('authenticated','qa_acl052_selftest',
    current_setting('kora.qa.prereq_truncate'), 'truncate table public.qa_acl052_selftest');
  insert into acl_selftests values ('ST-GRANTED-TRUNCATE-OBSERVED-ALLOW','ALLOW',r.observed,
    case when r.observed='ALLOW' then 'PASS' else 'FAIL' end, r.err_state, r.err_message);
  select * into r from pg_temp.acl_attempt('authenticated','qa_acl052_selftest',
    current_setting('kora.qa.prereq_trigger'),
    'create trigger qa_acl052_t before insert on public.qa_acl052_selftest for each row execute function qa_acl052_probe.noop()');
  insert into acl_selftests values ('ST-GRANTED-TRIGGER-OBSERVED-ALLOW','ALLOW',r.observed,
    case when r.observed='ALLOW' then 'PASS' else 'FAIL' end, r.err_state, r.err_message);
  select * into r from pg_temp.acl_attempt('authenticated','qa_acl052_selftest',
    current_setting('kora.qa.prereq_references'),
    'create table qa_acl052_probe.fk_probe(x integer references public.qa_acl052_selftest(id))');
  insert into acl_selftests values ('ST-GRANTED-REFERENCES-OBSERVED-ALLOW','ALLOW',r.observed,
    case when r.observed='ALLOW' then 'PASS' else 'FAIL' end, r.err_state, r.err_message);
  insert into acl_selftests values ('ST-CATALOG-OBSERVES-GRANT','ALLOW',
    case when has_table_privilege('authenticated','public.qa_acl052_selftest'::regclass,'TRUNCATE') then 'ALLOW' else 'DENY' end,
    case when has_table_privilege('authenticated','public.qa_acl052_selftest'::regclass,'TRUNCATE') then 'PASS' else 'FAIL' end);
  -- Unrelated errors must never be counted as DENY.
  select * into r from pg_temp.acl_attempt('authenticated','qa_acl052_missing', null,
    'truncate table public.qa_acl052_missing');
  insert into acl_selftests values ('ST-UNRELATED-ERROR-IS-INCONCLUSIVE','INCONCLUSIVE',r.observed,
    case when r.observed='INCONCLUSIVE' then 'PASS' else 'FAIL' end, r.err_state, r.err_message);
  select * into r from pg_temp.acl_attempt('authenticated','qa_acl052_selftest',
    'select 1/0', 'truncate table public.qa_acl052_selftest');
  insert into acl_selftests values ('ST-FAILED-PREREQ-IS-NOT-DENY','PREREQ_FAILED',r.observed,
    case when r.observed='PREREQ_FAILED' then 'PASS' else 'FAIL' end, r.err_state, r.err_message);
end $st$;
drop table public.qa_acl052_selftest;

-- Inherited privilege via a reachable role is detected by the MEM query shape.
-- The QA-only role, grant and membership live in a subtransaction that is
-- always rolled back; teardown verifies the role no longer exists.
do $inh$
declare v_hits bigint := -1; v_detail text := '';
begin
  begin
    create role qa_acl052_holder nologin;
    grant truncate on public.titulos to qa_acl052_holder;
    grant qa_acl052_holder to authenticated;
    select count(*), coalesce(string_agg(format('%s:%s:%s', r.rolname, c.relname, p.priv), ','), '')
      into v_hits, v_detail
    from pg_roles r
    cross join pg_class c join pg_namespace n on n.oid = c.relnamespace
    cross join unnest(array['TRUNCATE','TRIGGER','REFERENCES']) p(priv)
    where n.nspname = 'public' and c.relkind in ('r','p','v','m','f')
      and r.rolname not in ('anon','authenticated')
      and (pg_has_role('anon', r.oid, 'MEMBER') or pg_has_role('authenticated', r.oid, 'MEMBER'))
      and has_table_privilege(r.oid, c.oid, p.priv);
    raise exception using message = '__QA_ACL052_ROLLBACK__';
  exception when others then
    if sqlerrm <> '__QA_ACL052_ROLLBACK__' then v_detail := 'fixture error: ' || sqlstate || ' ' || sqlerrm; end if;
  end;
  insert into acl_selftests values ('ST-INHERITED-MEMBER-GRANT-DETECTED','PRESENT',
    case when v_hits > 0 then 'PRESENT' else 'NONE' end,
    case when v_hits > 0 and v_detail = 'qa_acl052_holder:titulos:TRUNCATE' then 'PASS' else 'FAIL' end, '', v_detail);
end $inh$;

-- ---------------------------------------------------------------------------
-- Fixture teardown and verification.
-- ---------------------------------------------------------------------------
drop schema qa_acl052_probe cascade;
select pg_temp.acl_record('FIXTURE-TEARDOWN','PRE','ALL','*','qa fixtures','cleanup','CLEAN',
  case when to_regnamespace('qa_acl052_probe') is null
        and to_regrole('qa_acl052_holder') is null
        and to_regclass('public.qa_acl052_future') is null
        and to_regclass('public.qa_acl052_selftest') is null
        and not has_schema_privilege('anon','public','CREATE')
        and not has_schema_privilege('authenticated','public','CREATE')
       then 'CLEAN' else 'DIRTY' end);

-- ---------------------------------------------------------------------------
-- Evidence and gate.
-- ---------------------------------------------------------------------------
\echo 'ACL052 results that are not PASS (FAIL rows block; RESIDUAL rows are documented):'
select id, actor, relation, operation, expected, observed, result, sqlstate, left(detail, 300) as detail
from acl_results where result <> 'PASS' order by result, id;
\echo 'ACL052 behavioural evidence sample (one row per domain/actor/operation):'
select distinct on (domain, actor, operation) id, domain, actor, relation, operation, observed, result, sqlstate, detail
from acl_results where class = 'BEH' order by domain, actor, operation, id;
\echo 'ACL052 self-tests:'
select * from acl_selftests order by id;
\echo 'ACL052 counts by class/domain/result:'
select class, domain, result, count(*) from acl_results group by 1,2,3 order by 1,2,3;

do $gate$
declare v_fail bigint; v_st bigint; v_total bigint; v_beh bigint; v_cat bigint;
begin
  select count(*) filter (where result = 'FAIL'), count(*),
         count(*) filter (where class = 'BEH'), count(*) filter (where class = 'CAT')
    into v_fail, v_total, v_beh, v_cat from acl_results;
  select count(*) filter (where result <> 'PASS') into v_st from acl_selftests;
  if (select count(*) from acl_selftests) <> 7 then
    raise exception 'ACL052 gate: expected 7 self-tests, got %', (select count(*) from acl_selftests);
  end if;
  if v_fail > 0 or v_st > 0 then
    raise exception 'ACL052 gate: % FAIL result(s), % failed self-test(s)', v_fail, v_st;
  end if;
  if v_cat = 0 or v_beh = 0 then
    raise exception 'ACL052 gate: empty matrix (catalog=%, behaviour=%)', v_cat, v_beh;
  end if;
  raise notice 'ACL052_GATE: PASS (results=% catalog=% behaviour=% residual=% selftests=7)',
    v_total, v_cat, v_beh, (select count(*) from acl_results where result = 'RESIDUAL');
end $gate$;
\echo 'ACL052_LEAST_PRIVILEGE: PASS'
