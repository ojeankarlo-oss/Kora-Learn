-- PR-PILOT-01 — functional/negative QA of SC-005 (ano e períodos letivos) and of the
-- official class creation (criar_turma). Disposable PostgreSQL only, after replay of
-- 001–053. Every call below is the database call the UI makes (src/lib/api.js),
-- executed as role authenticated (or anon) with the actor's JWT sub. Backend
-- authorization is what is tested; UI filters are never trusted.
-- Two schools (A, B). Everything runs in ONE transaction that is rolled back.
-- Criteria (mission numbering):
--   1 gestor A cria ano e períodos válidos      2 gestor A cria turma vinculada ao ano
--   3 gestor B não acessa a Escola A            4 professor não cria turma
--   5 aluno e anon não criam/alteram períodos   6 datas inválidas e sobreposições rejeitadas
--   7 turma criada não concede atribuição        8 atribuições canônicas continuam funcionando
--   9 turmas e matrículas anteriores íntegras
--   M calendários simultâneos por oferta (P2 #1 da auditoria Manus)
--   E correção controlada no planejamento (P2 #2 da auditoria Manus)
\set ON_ERROR_STOP on
begin;

create temp table sc005_qa (
  seq serial primary key, id text unique not null, criterion text not null, actor text not null,
  expected text not null, observed text not null, result text not null, detail text not null default ''
) on commit drop;

-- Runs p_sql as authenticated (or anon when p_sub is null) with JWT sub = p_sub.
-- Success persists (it is the UI action); an error rolls back only this subtransaction.
create function pg_temp.act(p_sub uuid, p_sql text, out ok boolean, out state text, out msg text, out val text)
language plpgsql as $$
begin
  ok := false; state := ''; msg := ''; val := null;
  begin
    perform set_config('request.jwt.claim.sub', coalesce(p_sub::text, ''), true);
    perform set_config('request.jwt.claims',
      case when p_sub is null then '' else json_build_object('sub', p_sub, 'role', 'authenticated')::text end, true);
    if p_sub is null then set local role anon; else set local role authenticated; end if;
    execute p_sql into val;
    ok := true;
  exception when others then
    get stacked diagnostics state = returned_sqlstate, msg = message_text;
  end;
  reset role;
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', '', true);
end $$;

-- expected: 'OK' (optionally with an exact value) or 'DENY:<SQLSTATE>' with the exact
-- control message pinned: an unrelated error with the same SQLSTATE never passes.
create function pg_temp.check(p_id text, p_criterion text, p_actor text, p_sub uuid, p_sql text,
  p_expected text, p_expected_val text default null, p_expected_msg text default null) returns text language plpgsql as $$
declare r record; v_observed text; v_ok boolean;
begin
  select * into r from pg_temp.act(p_sub, p_sql);
  v_observed := case when r.ok then 'OK' else 'DENY:' || r.state end;
  v_ok := v_observed = p_expected and (p_expected_val is null or r.val is not distinct from p_expected_val)
    and (p_expected not like 'DENY:%' or (p_expected_msg is not null and r.msg = p_expected_msg))
    and (p_expected_msg is null or r.msg = p_expected_msg);
  insert into sc005_qa(id, criterion, actor, expected, observed, result, detail)
  values (p_id, p_criterion, p_actor,
    p_expected || coalesce(' =' || p_expected_val, '') || coalesce(' msg=' || p_expected_msg, ''),
    v_observed || coalesce(' =' || r.val, ''),
    case when v_ok then 'PASS' else 'FAIL' end, r.msg);
  return r.val;
end $$;

create function pg_temp.assert_state(p_id text, p_criterion text, p_ok boolean, p_detail text) returns void
language sql as $$
  insert into sc005_qa(id, criterion, actor, expected, observed, result, detail)
  values (p_id, p_criterion, 'owner-state', 'TRUE', coalesce(p_ok::text, 'null'),
    case when coalesce(p_ok, false) then 'PASS' else 'FAIL' end, p_detail);
$$;

-- ---------------------------------------------------------------------------
-- Fixtures (synthetic, *.invalid). School A: units Sede A (active) and Polo A
-- (inactive); courses A1 (active, subject Mat) and A0 (inactive); legacy class
-- "Legado 7A" (no school year) with one enrollment. School B: unit, course, class.
-- ---------------------------------------------------------------------------
insert into auth.users(id, email, email_confirmed_at) values
 ('c3000000-0000-0000-0000-000000000001','sc005-gestor-a@sc005qa.invalid',now()),
 ('c3000000-0000-0000-0000-000000000002','sc005-prof-a@sc005qa.invalid',now()),
 ('c3000000-0000-0000-0000-000000000003','sc005-aluno-a@sc005qa.invalid',now()),
 ('c3000000-0000-0000-0000-000000000004','sc005-prof-a2@sc005qa.invalid',now()),
 ('d3000000-0000-0000-0000-000000000001','sc005-gestor-b@sc005qa.invalid',now()),
 ('d3000000-0000-0000-0000-000000000002','sc005-prof-b@sc005qa.invalid',now());
insert into public.tenants(id, nome, slug, ativo) values
 ('c1000000-0000-0000-0000-000000000001','SC005 QA Escola A','sc005-qa-escola-a',true),
 ('d1000000-0000-0000-0000-000000000001','SC005 QA Escola B','sc005-qa-escola-b',true);
insert into public.unidades(id, tenant_id, nome, ativo) values
 ('c2000000-0000-0000-0000-000000000001','c1000000-0000-0000-0000-000000000001','Sede A',true),
 ('c2000000-0000-0000-0000-000000000002','c1000000-0000-0000-0000-000000000001','Polo A inativo',false),
 ('d2000000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001','Sede B',true);
insert into public.usuarios(id, auth_user_id, tenant_id, unidade_id, perfil, nome, email, ativo) values
 ('c4000000-0000-0000-0000-000000000001','c3000000-0000-0000-0000-000000000001','c1000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','gestor','SC005 Gestor A','sc005-gestor-a@sc005qa.invalid',true),
 ('c4000000-0000-0000-0000-000000000002','c3000000-0000-0000-0000-000000000002','c1000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','professor','SC005 Prof A','sc005-prof-a@sc005qa.invalid',true),
 ('c4000000-0000-0000-0000-000000000003','c3000000-0000-0000-0000-000000000003','c1000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','aluno','SC005 Aluno A','sc005-aluno-a@sc005qa.invalid',true),
 ('c4000000-0000-0000-0000-000000000004','c3000000-0000-0000-0000-000000000004','c1000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','professor','SC005 Prof A2','sc005-prof-a2@sc005qa.invalid',true),
 ('d4000000-0000-0000-0000-000000000001','d3000000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001','d2000000-0000-0000-0000-000000000001','gestor','SC005 Gestor B','sc005-gestor-b@sc005qa.invalid',true),
 ('d4000000-0000-0000-0000-000000000002','d3000000-0000-0000-0000-000000000002','d1000000-0000-0000-0000-000000000001','d2000000-0000-0000-0000-000000000001','professor','SC005 Prof B','sc005-prof-b@sc005qa.invalid',true);
insert into public.cursos(id, tenant_id, nome, ativo) values
 ('c5000000-0000-0000-0000-000000000001','c1000000-0000-0000-0000-000000000001','SC005 Curso A1',true),
 ('c5000000-0000-0000-0000-000000000002','c1000000-0000-0000-0000-000000000001','SC005 Curso A0 inativo',false),
 ('d5000000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001','SC005 Curso B1',true);
insert into public.disciplinas(id, curso_id, tenant_id, nome, ordem) values
 ('c6000000-0000-0000-0000-000000000001','c5000000-0000-0000-0000-000000000001','c1000000-0000-0000-0000-000000000001','SC005 Mat',1),
 ('d6000000-0000-0000-0000-000000000001','d5000000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001','SC005 Mat B',1);
insert into public.turmas(id, tenant_id, curso_id, unidade_id, nome, ativa) values
 ('c7000000-0000-0000-0000-000000000001','c1000000-0000-0000-0000-000000000001','c5000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','Legado 7A',true),
 ('d7000000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001','d5000000-0000-0000-0000-000000000001','d2000000-0000-0000-0000-000000000001','Legado 7B',true);
insert into public.matriculas(id, tenant_id, usuario_id, curso_id, turma_id, unidade_id, situacao) values
 ('c8000000-0000-0000-0000-000000000001','c1000000-0000-0000-0000-000000000001','c4000000-0000-0000-0000-000000000003','c5000000-0000-0000-0000-000000000001','c7000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','ativa');

\set GA '''c3000000-0000-0000-0000-000000000001'''
\set PA '''c3000000-0000-0000-0000-000000000002'''
\set AL '''c3000000-0000-0000-0000-000000000003'''
\set P2 '''c3000000-0000-0000-0000-000000000004'''
\set GB '''d3000000-0000-0000-0000-000000000001'''
\set PB '''d3000000-0000-0000-0000-000000000002'''
\set ANON 'null'

-- Snapshot of legacy rows (criterion 9): compared at the end.
select set_config('sc005.legacy_before',
  (select md5(string_agg(to_jsonb(t)::text, '|' order by t.id)) from public.turmas t
    where t.tenant_id in ('c1000000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001'))
  || ':' ||
  (select md5(string_agg(to_jsonb(m)::text, '|' order by m.id)) from public.matriculas m
    where m.tenant_id = 'c1000000-0000-0000-0000-000000000001'), true) is not null as legacy_snapshot;

-- Exact UI calls (src/lib/api.js) as SQL text.
create function pg_temp.sql_ano(p_nome text, p_ini text, p_fim text, p_regime text) returns text language sql as $$
  select format('select public.criar_ano_letivo(%L, %L::date, %L::date, %L)::text', p_nome, p_ini, p_fim, p_regime) $$;
create function pg_temp.sql_ano_of(p_nome text, p_ini text, p_fim text, p_regime text, p_oferta text) returns text language sql as $$
  select format('select public.criar_ano_letivo(%L, %L::date, %L::date, %L, %L)::text', p_nome, p_ini, p_fim, p_regime, p_oferta) $$;
create function pg_temp.sql_corrigir_ano(p_ano text, p_nome text, p_ini text, p_fim text, p_regime text, p_oferta text) returns text language sql as $$
  select format('select public.corrigir_ano_letivo(%L::uuid, %L, %L::date, %L::date, %L, %L)::text', p_ano, p_nome, p_ini, p_fim, p_regime, p_oferta) $$;
create function pg_temp.sql_corrigir_periodo(p_periodo text, p_nome text, p_ini text, p_fim text) returns text language sql as $$
  select format('select public.corrigir_periodo_letivo(%L::uuid, %L, %L::date, %L::date)::text', p_periodo, p_nome, p_ini, p_fim) $$;
create function pg_temp.sql_periodo(p_ano text, p_ordem int, p_nome text, p_ini text, p_fim text) returns text language sql as $$
  select format('select public.criar_periodo_letivo(%L::uuid, %s, %L, %L::date, %L::date)::text', p_ano, p_ordem, p_nome, p_ini, p_fim) $$;
create function pg_temp.sql_situacao(p_ano text, p_sit text) returns text language sql as $$
  select format('select public.alterar_situacao_ano_letivo(%L::uuid, %L)::text', p_ano, p_sit) $$;
create function pg_temp.sql_turma(p_ano text, p_curso text, p_unidade text, p_nome text, p_ini text default null, p_fim text default null) returns text language sql as $$
  select format('select public.criar_turma(%L::uuid, %L::uuid, %L::uuid, %L, null, %L::date, %L::date)::text', p_ano, p_curso, p_unidade, p_nome, p_ini, p_fim) $$;
-- listarAnosLetivos(): "nome|situacao|regime" of the years visible to the actor.
create function pg_temp.sql_list_anos() returns text language sql as $f$
  select $q$select coalesce(string_agg(nome || '|' || situacao || '|' || regime, ',' order by data_inicio), '') from public.anos_letivos$q$ $f$;
-- listarPeriodosLetivos(ano): "ordem:nome" ordered.
create function pg_temp.sql_list_periodos(p_ano text) returns text language sql as $$
  select format($q$select coalesce(string_agg(ordem || ':' || nome, ',' order by ordem), '') from public.periodos_letivos where ano_letivo_id = %L$q$, p_ano) $$;
-- listarTurmasGestao(ano): names of classes of the year visible to the actor.
create function pg_temp.sql_list_turmas(p_ano text) returns text language sql as $$
  select format($q$select coalesce(string_agg(nome, ',' order by nome), '') from public.turmas where ano_letivo_id = %L$q$, p_ano) $$;
create function pg_temp.sql_my() returns text language sql as $f$
  select $q$select coalesce(string_agg(class_name || '/' || subject_name, ',' order by class_name, subject_name), '') from public.my_teacher_assignments()$q$ $f$;

-- ---------------------------------------------------------------------------
-- Criterion 8 (setup): canonical assignment on the legacy class, before SC-005 use.
-- ---------------------------------------------------------------------------
select set_config('sc005.attr_legacy', pg_temp.check('C8-GESTOR-ATRIBUI-PROF-A-LEGADO-7A','8','gestor A',:GA,
  format('select public.create_teacher_assignment(%L::uuid, %L::uuid, %L::uuid)::text',
    'c4000000-0000-0000-0000-000000000002','c7000000-0000-0000-0000-000000000001','c6000000-0000-0000-0000-000000000001'),'OK'), true) is not null as attr_legacy;

-- ---------------------------------------------------------------------------
-- Criterion 1: gestor A creates a school year and ordered periods (bimestral).
-- ---------------------------------------------------------------------------
select set_config('sc005.ano_a', pg_temp.check('C1-GESTOR-A-CRIA-ANO-2027','1','gestor A',:GA,
  pg_temp.sql_ano('  Ano   Letivo 2027 ','2027-02-01','2027-12-15','bimestral'),'OK'), true) is not null as ano_a;
select pg_temp.check('C1-GESTOR-A-CRIA-1-BIMESTRE','1','gestor A',:GA,pg_temp.sql_periodo(current_setting('sc005.ano_a'),1,'1º bimestre','2027-02-01','2027-04-15'),'OK');
select pg_temp.check('C1-GESTOR-A-CRIA-2-BIMESTRE','1','gestor A',:GA,pg_temp.sql_periodo(current_setting('sc005.ano_a'),2,'2º bimestre','2027-04-16','2027-06-30'),'OK');
select pg_temp.check('C1-GESTOR-A-CRIA-4-BIMESTRE-FORA-DE-ORDEM','1','gestor A',:GA,pg_temp.sql_periodo(current_setting('sc005.ano_a'),4,'4º bimestre','2027-10-01','2027-12-15'),'OK');
select pg_temp.check('C1-GESTOR-A-CRIA-3-BIMESTRE','1','gestor A',:GA,pg_temp.sql_periodo(current_setting('sc005.ano_a'),3,'3º bimestre','2027-08-01','2027-09-30'),'OK');
select pg_temp.check('C1-GESTOR-A-LISTA-ANOS','1','gestor A',:GA,pg_temp.sql_list_anos(),'OK','Ano Letivo 2027|planejamento|bimestral');
select pg_temp.check('C1-GESTOR-A-LISTA-PERIODOS-ORDENADOS','1','gestor A',:GA,pg_temp.sql_list_periodos(current_setting('sc005.ano_a')),'OK',
  '1:1º bimestre,2:2º bimestre,3:3º bimestre,4:4º bimestre');
select pg_temp.assert_state('C1-CRIADO-POR-E-TENANT-DA-SESSAO','1',
  (select a.criado_por = 'c4000000-0000-0000-0000-000000000001' and a.tenant_id = 'c1000000-0000-0000-0000-000000000001'
     from public.anos_letivos a where a.id = current_setting('sc005.ano_a')::uuid),
  'criado_por and tenant_id come from the session, not from the client');
-- Other modalities are configurable per year (no universal modality is assumed).
select set_config('sc005.ano_a_2028', pg_temp.check('C1-GESTOR-A-CRIA-ANO-2028-SEMESTRAL','1','gestor A',:GA,
  pg_temp.sql_ano('Ano Letivo 2028','2028-02-01','2028-12-15','semestral'),'OK'), true) is not null as ano_2028;
select pg_temp.check('C1-SEMESTRAL-1-SEMESTRE','1','gestor A',:GA,pg_temp.sql_periodo(current_setting('sc005.ano_a_2028'),1,'1º semestre','2028-02-01','2028-07-10'),'OK');
select pg_temp.check('C1-SEMESTRAL-NAO-ACEITA-3-PERIODO','1','gestor A',:GA,pg_temp.sql_periodo(current_setting('sc005.ano_a_2028'),3,'3º semestre','2028-11-01','2028-12-15'),
  'DENY:23514',null,'ordem do periodo excede o regime semestral do ano letivo');

-- ---------------------------------------------------------------------------
-- Criterion 6: invalid dates, overlaps and inconsistencies are rejected.
-- ---------------------------------------------------------------------------
select pg_temp.check('C6-ANO-FIM-ANTES-DO-INICIO','6','gestor A',:GA,pg_temp.sql_ano('Ano invertido','2030-12-01','2030-02-01','bimestral'),
  'DENY:22023',null,'datas do ano letivo invalidas');
select pg_temp.check('C6-ANO-LONGO-DEMAIS','6','gestor A',:GA,pg_temp.sql_ano('Ano longo','2030-01-01','2033-01-01','bimestral'),
  'DENY:22023',null,'datas do ano letivo invalidas');
select pg_temp.check('C6-ANO-REGIME-INVALIDO','6','gestor A',:GA,pg_temp.sql_ano('Ano mensal','2030-02-01','2030-12-01','mensal'),
  'DENY:22023',null,'regime do ano letivo invalido');
select pg_temp.check('C6-ANO-SOBREPOSTO','6','gestor A',:GA,pg_temp.sql_ano('Ano sobreposto','2027-12-01','2028-01-31','trimestral'),
  'DENY:23514',null,'ano letivo sobreposto a outro ano letivo da mesma oferta nesta escola');
select pg_temp.check('C6-ANO-NOME-DUPLICADO-NORMALIZADO','6','gestor A',:GA,pg_temp.sql_ano('ano letivo 2027','2031-02-01','2031-12-15','bimestral'),
  'DENY:23505',null,'ja existe ano letivo com este nome nesta oferta da escola');
select pg_temp.check('C6-PERIODO-FORA-DO-ANO','6','gestor A',:GA,pg_temp.sql_periodo(current_setting('sc005.ano_a_2028'),2,'2º semestre','2028-07-11','2029-01-10'),
  'DENY:23514',null,'periodo fora das datas do ano letivo');
select pg_temp.check('C6-PERIODO-SOBREPOSTO','6','gestor A',:GA,pg_temp.sql_periodo(current_setting('sc005.ano_a_2028'),2,'2º semestre','2028-07-01','2028-12-15'),
  'DENY:23514',null,'periodo sobreposto a outro periodo do mesmo ano letivo');
select pg_temp.check('C6-PERIODO-ORDEM-INCOERENTE','6','gestor A',:GA,
  pg_temp.sql_periodo(current_setting('sc005.ano_a_2028'),2,'2º semestre antes do 1º','2028-02-01','2028-02-01'),
  'DENY:23514',null,'periodo sobreposto a outro periodo do mesmo ano letivo');
select set_config('sc005.ano_a_2029', pg_temp.check('C6-SETUP-ANO-2029-TRIMESTRAL','6','gestor A',:GA,
  pg_temp.sql_ano('Ano Letivo 2029','2029-02-01','2029-12-15','trimestral'),'OK'), true) is not null as ano_2029;
select pg_temp.check('C6-SETUP-2029-2-TRIMESTRE','6','gestor A',:GA,pg_temp.sql_periodo(current_setting('sc005.ano_a_2029'),2,'2º trimestre','2029-06-01','2029-08-31'),'OK');
select pg_temp.check('C6-PERIODO-ORDEM-1-DEPOIS-DO-2','6','gestor A',:GA,pg_temp.sql_periodo(current_setting('sc005.ano_a_2029'),1,'1º trimestre tardio','2029-09-01','2029-10-31'),
  'DENY:23514',null,'ordem do periodo incoerente com as datas dos demais periodos');
select pg_temp.check('C6-PERIODO-ORDEM-DUPLICADA','6','gestor A',:GA,pg_temp.sql_periodo(current_setting('sc005.ano_a_2029'),2,'2º trimestre bis','2029-11-01','2029-11-30'),
  'DENY:23505',null,'ja existe periodo com esta ordem neste ano letivo');
select pg_temp.check('C6-PERIODO-DATAS-INVERTIDAS','6','gestor A',:GA,pg_temp.sql_periodo(current_setting('sc005.ano_a_2029'),3,'3º trimestre','2029-12-01','2029-11-01'),
  'DENY:22023',null,'datas do periodo invalidas');
-- The structural guard does not depend on the RPC: a direct PostgREST insert is held too.
select pg_temp.check('C6-INSERT-DIRETO-SOBREPOSTO-BARRADO-PELO-TRIGGER','6','gestor A',:GA,
  format('insert into public.periodos_letivos(tenant_id, ano_letivo_id, ordem, nome, data_inicio, data_fim) values (%L, %L, 3, %L, %L, %L) returning id::text',
    'c1000000-0000-0000-0000-000000000001', current_setting('sc005.ano_a_2029'), 'direto', '2029-08-01', '2029-12-15'),
  'DENY:23514',null,'periodo sobreposto a outro periodo do mesmo ano letivo');
select pg_temp.assert_state('C6-NENHUM-PERIODO-INVALIDO-PERSISTIU','6',
  (select count(*) from public.periodos_letivos where tenant_id = 'c1000000-0000-0000-0000-000000000001') = 6
  and (select count(*) from public.anos_letivos where tenant_id = 'c1000000-0000-0000-0000-000000000001') = 3,
  'School A: 3 years, 6 periods (4 + 1 + 1)');

-- ---------------------------------------------------------------------------
-- Criterion 2: gestor A creates a class linked to the year (official function).
-- ---------------------------------------------------------------------------
select set_config('sc005.turma_a', pg_temp.check('C2-GESTOR-A-CRIA-TURMA-6A','2','gestor A',:GA,
  pg_temp.sql_turma(current_setting('sc005.ano_a'),'c5000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','  6º  Ano A '),'OK'), true) is not null as turma_a;
select pg_temp.assert_state('C2-TURMA-COM-ANO-UNIDADE-E-DATAS-DO-ANO','2',
  (select t.ano_letivo_id = current_setting('sc005.ano_a')::uuid and t.tenant_id = 'c1000000-0000-0000-0000-000000000001'
      and t.unidade_id = 'c2000000-0000-0000-0000-000000000001' and t.nome = '6º Ano A' and t.ativa
      and t.data_inicio = '2027-02-01' and t.data_fim = '2027-12-15'
     from public.turmas t where t.id = current_setting('sc005.turma_a')::uuid),
  'linked to year, unit, normalized name, dates defaulted to the year');
select pg_temp.check('C2-TURMA-DUPLICADA-NORMALIZADA','2','gestor A',:GA,
  pg_temp.sql_turma(current_setting('sc005.ano_a'),'c5000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','6º ano a'),
  'DENY:23505',null,'ja existe turma com este nome neste ano letivo, curso e unidade');
-- Race backstop: a direct insert that skips the RPC pre-check hits the unique index.
select pg_temp.check('C2-INSERT-DIRETO-DUPLICADO-BARRADO-PELO-INDICE','2','gestor A',:GA,
  format('insert into public.turmas(tenant_id, curso_id, unidade_id, ano_letivo_id, nome) values (%L, %L, %L, %L, %L) returning id::text',
    'c1000000-0000-0000-0000-000000000001','c5000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001', current_setting('sc005.ano_a'), '6º ANO   A'),
  'DENY:23505',null,'duplicate key value violates unique constraint "turmas_ano_curso_unidade_nome_key_sc005"');
select pg_temp.check('C2-MESMO-NOME-OUTRO-ANO-PERMITIDO','2','gestor A',:GA,
  pg_temp.sql_turma(current_setting('sc005.ano_a_2028'),'c5000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','6º Ano A'),'OK');
select pg_temp.check('C2-CURSO-INATIVO','2','gestor A',:GA,
  pg_temp.sql_turma(current_setting('sc005.ano_a'),'c5000000-0000-0000-0000-000000000002','c2000000-0000-0000-0000-000000000001','6º Ano B'),
  'DENY:23514',null,'curso nao encontrado ou inativo nesta escola');
select pg_temp.check('C2-UNIDADE-INATIVA','2','gestor A',:GA,
  pg_temp.sql_turma(current_setting('sc005.ano_a'),'c5000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000002','6º Ano B'),
  'DENY:23514',null,'unidade nao encontrada ou inativa nesta escola');
select pg_temp.check('C2-DATAS-FORA-DO-ANO','2','gestor A',:GA,
  pg_temp.sql_turma(current_setting('sc005.ano_a'),'c5000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','6º Ano B','2027-01-10','2027-06-30'),
  'DENY:23514',null,'datas da turma fora do ano letivo');
select pg_temp.check('C2-NOME-VAZIO','2','gestor A',:GA,
  pg_temp.sql_turma(current_setting('sc005.ano_a'),'c5000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','   '),
  'DENY:22023',null,'nome da turma invalido');
select pg_temp.check('C2-UPDATE-DIRETO-DATAS-FORA-DO-ANO','2','gestor A',:GA,
  format('update public.turmas set data_fim = %L where id = %L returning id::text', '2028-03-01', current_setting('sc005.turma_a')),
  'DENY:23514',null,'datas da turma fora do ano letivo');
select pg_temp.check('C2-TURMA-NAO-PODE-SER-DESVINCULADA','2','gestor A',:GA,
  format('update public.turmas set ano_letivo_id = null where id = %L returning id::text', current_setting('sc005.turma_a')),
  'DENY:23514',null,'turma nao pode ser desvinculada do ano letivo');
select pg_temp.check('C2-GESTOR-A-LISTA-TURMAS-DO-ANO','2','gestor A',:GA,pg_temp.sql_list_turmas(current_setting('sc005.ano_a')),'OK','6º Ano A');

-- ---------------------------------------------------------------------------
-- Criterion 3: gestor B (another school) cannot read nor use School A data.
-- ---------------------------------------------------------------------------
select set_config('sc005.ano_b', pg_temp.check('C3-GESTOR-B-CRIA-O-PROPRIO-ANO-2027','3','gestor B',:GB,
  pg_temp.sql_ano('Ano Letivo 2027','2027-02-01','2027-12-15','trimestral'),'OK'), true) is not null as ano_b;
select pg_temp.check('C3-GESTOR-B-VE-SO-O-PROPRIO-ANO','3','gestor B',:GB,pg_temp.sql_list_anos(),'OK','Ano Letivo 2027|planejamento|trimestral');
select pg_temp.check('C3-GESTOR-B-NAO-VE-PERIODOS-DA-A','3','gestor B',:GB,pg_temp.sql_list_periodos(current_setting('sc005.ano_a')),'OK','');
select pg_temp.check('C3-GESTOR-B-NAO-VE-TURMA-DA-A','3','gestor B',:GB,pg_temp.sql_list_turmas(current_setting('sc005.ano_a')),'OK','');
select pg_temp.check('C3-GESTOR-B-NAO-CRIA-PERIODO-NO-ANO-DA-A','3','gestor B',:GB,
  pg_temp.sql_periodo(current_setting('sc005.ano_a'),1,'intruso','2027-02-01','2027-02-10'),
  'DENY:23514',null,'ano letivo nao encontrado nesta escola');
select pg_temp.check('C3-GESTOR-B-NAO-CRIA-TURMA-NO-ANO-DA-A','3','gestor B',:GB,
  pg_temp.sql_turma(current_setting('sc005.ano_a'),'d5000000-0000-0000-0000-000000000001','d2000000-0000-0000-0000-000000000001','Intrusa'),
  'DENY:23514',null,'ano letivo nao encontrado nesta escola');
select pg_temp.check('C3-GESTOR-B-NAO-USA-UNIDADE-DA-A','3','gestor B',:GB,
  pg_temp.sql_turma(current_setting('sc005.ano_b'),'d5000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','Intrusa'),
  'DENY:23514',null,'unidade nao encontrada ou inativa nesta escola');
select pg_temp.check('C3-GESTOR-B-NAO-USA-CURSO-DA-A','3','gestor B',:GB,
  pg_temp.sql_turma(current_setting('sc005.ano_b'),'c5000000-0000-0000-0000-000000000001','d2000000-0000-0000-0000-000000000001','Intrusa'),
  'DENY:23514',null,'curso nao encontrado ou inativo nesta escola');
select pg_temp.check('C3-GESTOR-B-NAO-ENCERRA-ANO-DA-A','3','gestor B',:GB,pg_temp.sql_situacao(current_setting('sc005.ano_a'),'encerrado'),
  'DENY:23514',null,'ano letivo nao encontrado nesta escola');
select pg_temp.check('C3-INSERT-DIRETO-PERIODO-COM-TENANT-A','3','gestor B',:GB,
  format('insert into public.periodos_letivos(tenant_id, ano_letivo_id, ordem, nome, data_inicio, data_fim) values (%L, %L, 3, %L, %L, %L) returning id::text',
    'c1000000-0000-0000-0000-000000000001', current_setting('sc005.ano_a'), 'intruso', '2027-07-01', '2027-07-20'),
  'DENY:42501',null,'escrita fora da escola da sessao');
select pg_temp.check('C3-INSERT-DIRETO-PERIODO-TENANT-B-NO-ANO-DA-A','3','gestor B',:GB,
  format('insert into public.periodos_letivos(tenant_id, ano_letivo_id, ordem, nome, data_inicio, data_fim) values (%L, %L, 3, %L, %L, %L) returning id::text',
    'd1000000-0000-0000-0000-000000000001', current_setting('sc005.ano_a'), 'intruso', '2027-07-01', '2027-07-20'),
  'DENY:23514',null,'ano letivo nao encontrado nesta escola');
select pg_temp.check('C3-INSERT-DIRETO-TURMA-B-COM-ANO-DA-A','3','gestor B',:GB,
  format('insert into public.turmas(tenant_id, curso_id, unidade_id, ano_letivo_id, nome) values (%L, %L, %L, %L, %L) returning id::text',
    'd1000000-0000-0000-0000-000000000001','d5000000-0000-0000-0000-000000000001','d2000000-0000-0000-0000-000000000001', current_setting('sc005.ano_a'), 'Intrusa'),
  'DENY:23514',null,'ano letivo nao encontrado nesta escola');
select pg_temp.check('C3-GESTOR-B-UPDATE-ANO-DA-A-SEM-EFEITO','3','gestor B',:GB,
  format('with x as (update public.anos_letivos set situacao = %L where id = %L returning 1) select count(*)::text from x', 'encerrado', current_setting('sc005.ano_a')),
  'OK','0');
-- Owner-level structural proof: even a privileged writer cannot cross schools.
select pg_temp.assert_state('C3-FK-COMPOSTA-BARRA-ESCRITA-PRIVILEGIADA','3',
  (select bool_and(ok) from (
     select exists (select 1 from pg_constraint where conname = 'turmas_ano_letivo_tenant_fk_sc005' and convalidated) as ok
     union all select exists (select 1 from pg_constraint where conname = 'periodos_letivos_ano_tenant_fk_sc005' and convalidated)
   ) s),
  'tenant-aware composite FKs installed and validated');
do $cross$
declare v_state text;
begin
  begin
    -- Owner disables the SC-005 guard trigger: only the composite FK may stop it.
    alter table public.turmas disable trigger trg_sc005_turma_ano_letivo_guard;
    insert into public.turmas(tenant_id, curso_id, unidade_id, ano_letivo_id, nome)
    values ('d1000000-0000-0000-0000-000000000001','d5000000-0000-0000-0000-000000000001','d2000000-0000-0000-0000-000000000001',
            current_setting('sc005.ano_a')::uuid, 'Intrusa privilegiada');
    v_state := 'INSERTED';
    raise exception '__SC005_UNDO__';
  exception when others then
    if v_state is null then get stacked diagnostics v_state = returned_sqlstate; end if;
  end;
  perform pg_temp.assert_state('C3-OWNER-SEM-TRIGGER-AINDA-BARRADO-PELA-FK','3', v_state = '23503',
    'owner insert of a School B class into School A year with the guard disabled: ' || v_state);
  perform pg_temp.assert_state('C3-TRIGGER-REATIVADO-APOS-PROVA','3',
    (select tgenabled = 'O' from pg_trigger where tgname = 'trg_sc005_turma_ano_letivo_guard'), 'guard trigger enabled again');
end $cross$;

-- ---------------------------------------------------------------------------
-- Criterion 4: a teacher (with or without assignments) cannot create classes/years.
-- ---------------------------------------------------------------------------
select pg_temp.check('C4-PROF-A-NAO-CRIA-TURMA','4','prof A',:PA,
  pg_temp.sql_turma(current_setting('sc005.ano_a'),'c5000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','Turma do professor'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C4-PROF-SEM-ATRIBUICAO-NAO-CRIA-TURMA','4','prof A2',:P2,
  pg_temp.sql_turma(current_setting('sc005.ano_a'),'c5000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','Turma do professor'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C4-PROF-A-INSERT-DIRETO-TURMA','4','prof A',:PA,
  format('insert into public.turmas(tenant_id, curso_id, unidade_id, ano_letivo_id, nome) values (%L, %L, %L, %L, %L) returning id::text',
    'c1000000-0000-0000-0000-000000000001','c5000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001', current_setting('sc005.ano_a'), 'Direta do professor'),
  'DENY:42501',null,'new row violates row-level security policy for table "turmas"');
select pg_temp.check('C4-PROF-A-NAO-CRIA-ANO','4','prof A',:PA,pg_temp.sql_ano('Ano do professor','2035-02-01','2035-12-01','bimestral'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C4-PROF-A-NAO-VE-ANOS','4','prof A',:PA,pg_temp.sql_list_anos(),'OK','');
select pg_temp.check('C4-PROF-B-NAO-CRIA-TURMA','4','prof B',:PB,
  pg_temp.sql_turma(current_setting('sc005.ano_b'),'d5000000-0000-0000-0000-000000000001','d2000000-0000-0000-0000-000000000001','Turma do professor B'),
  'DENY:42501',null,'gestao ativa da escola requerida');

-- ---------------------------------------------------------------------------
-- Criterion 5: students and anon do not create or change years/periods.
-- ---------------------------------------------------------------------------
select pg_temp.check('C5-ALUNO-NAO-CRIA-ANO','5','aluno A',:AL,pg_temp.sql_ano('Ano do aluno','2035-02-01','2035-12-01','bimestral'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C5-ALUNO-NAO-CRIA-PERIODO','5','aluno A',:AL,pg_temp.sql_periodo(current_setting('sc005.ano_a_2029'),1,'aluno','2029-02-01','2029-03-01'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C5-ALUNO-NAO-ALTERA-SITUACAO','5','aluno A',:AL,pg_temp.sql_situacao(current_setting('sc005.ano_a'),'encerrado'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C5-ALUNO-INSERT-DIRETO-PERIODO','5','aluno A',:AL,
  format('insert into public.periodos_letivos(tenant_id, ano_letivo_id, ordem, nome, data_inicio, data_fim) values (%L, %L, 1, %L, %L, %L) returning id::text',
    'c1000000-0000-0000-0000-000000000001', current_setting('sc005.ano_a_2029'), 'aluno', '2029-02-01', '2029-03-01'),
  'DENY:42501',null,'new row violates row-level security policy for table "periodos_letivos"');
select pg_temp.check('C5-ALUNO-UPDATE-DIRETO-SEM-EFEITO','5','aluno A',:AL,
  format('with x as (update public.anos_letivos set situacao = %L where id = %L returning 1) select count(*)::text from x', 'encerrado', current_setting('sc005.ano_a')),
  'OK','0');
select pg_temp.check('C5-ALUNO-NAO-VE-ANOS','5','aluno A',:AL,pg_temp.sql_list_anos(),'OK','');
select pg_temp.check('C5-ANON-NAO-CRIA-ANO','5','anon',:ANON,pg_temp.sql_ano('Ano anonimo','2035-02-01','2035-12-01','bimestral'),
  'DENY:42501',null,'permission denied for function criar_ano_letivo');
select pg_temp.check('C5-ANON-NAO-CRIA-PERIODO','5','anon',:ANON,pg_temp.sql_periodo(current_setting('sc005.ano_a_2029'),1,'anon','2029-02-01','2029-03-01'),
  'DENY:42501',null,'permission denied for function criar_periodo_letivo');
select pg_temp.check('C5-ANON-NAO-CRIA-TURMA','5','anon',:ANON,
  pg_temp.sql_turma(current_setting('sc005.ano_a'),'c5000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','Anon'),
  'DENY:42501',null,'permission denied for function criar_turma');
select pg_temp.check('C5-ANON-NAO-ALTERA-SITUACAO','5','anon',:ANON,pg_temp.sql_situacao(current_setting('sc005.ano_a'),'encerrado'),
  'DENY:42501',null,'permission denied for function alterar_situacao_ano_letivo');
select pg_temp.check('C5-ANON-NAO-LE-ANOS','5','anon',:ANON,'select count(*)::text from public.anos_letivos',
  'DENY:42501',null,'permission denied for table anos_letivos');
select pg_temp.check('C5-ANON-NAO-LE-PERIODOS','5','anon',:ANON,'select count(*)::text from public.periodos_letivos',
  'DENY:42501',null,'permission denied for table periodos_letivos');
select pg_temp.check('C5-ANON-INSERT-DIRETO-PERIODO','5','anon',:ANON,
  format('insert into public.periodos_letivos(tenant_id, ano_letivo_id, ordem, nome, data_inicio, data_fim) values (%L, %L, 1, %L, %L, %L) returning id::text',
    'c1000000-0000-0000-0000-000000000001', current_setting('sc005.ano_a_2029'), 'anon', '2029-02-01', '2029-03-01'),
  'DENY:42501',null,'permission denied for table periodos_letivos');
-- Even management cannot rewrite authorship/structure or delete: history is preserved.
select pg_temp.check('C5-GESTOR-NAO-REESCREVE-AUTORIA-DO-ANO','5','gestor A',:GA,
  format('update public.anos_letivos set criado_por = null where id = %L returning id::text', current_setting('sc005.ano_a')),
  'DENY:42501',null,'permission denied for table anos_letivos');
select pg_temp.check('C5-GESTOR-NAO-APAGA-PERIODO','5','gestor A',:GA,
  format('delete from public.periodos_letivos where ano_letivo_id = %L returning id::text', current_setting('sc005.ano_a')),
  'DENY:42501',null,'permission denied for table periodos_letivos');
select pg_temp.check('C5-GESTOR-NAO-APAGA-ANO','5','gestor A',:GA,
  format('delete from public.anos_letivos where id = %L returning id::text', current_setting('sc005.ano_a')),
  'DENY:42501',null,'permission denied for table anos_letivos');

-- ---------------------------------------------------------------------------
-- Criterion 7: class creation grants no teacher access; only SC-004 does.
-- ---------------------------------------------------------------------------
select pg_temp.assert_state('C7-NENHUMA-ATRIBUICAO-NA-TURMA-NOVA','7',
  not exists (select 1 from public.atribuicoes_academicas_professor where turma_id = current_setting('sc005.turma_a')::uuid)
  and not exists (select 1 from public.professores_turmas where turma_id = current_setting('sc005.turma_a')::uuid),
  'no canonical assignment and no legacy link created by criar_turma');
select pg_temp.check('C7-PROF-A-NAO-RECEBE-TURMA-NOVA','7','prof A',:PA,pg_temp.sql_my(),'OK','Legado 7A/SC005 Mat');
select pg_temp.check('C7-PROF-A2-SEM-TURMAS','7','prof A2',:P2,pg_temp.sql_my(),'OK','');
select pg_temp.check('C7-PROF-A-NAO-REGISTRA-AULA-NA-TURMA-NOVA','7','prof A',:PA,
  format('insert into public.registros_aula(tenant_id, turma_id, disciplina_id, professor_id, data_aula, ambiente) values (%L, %L, %L, %L, current_date, %L) returning id::text',
    'c1000000-0000-0000-0000-000000000001', current_setting('sc005.turma_a'), 'c6000000-0000-0000-0000-000000000001', 'c4000000-0000-0000-0000-000000000002', 'SC005 QA'),
  'DENY:42501',null,'new row violates row-level security policy for table "registros_aula"');
-- The canonical mechanism (SC-004) is what grants access, also on new classes.
select set_config('sc005.attr_nova', pg_temp.check('C7-SC004-ATRIBUI-PROF-A2-NA-TURMA-NOVA','7','gestor A',:GA,
  format('select public.create_teacher_assignment(%L::uuid, %L::uuid, %L::uuid)::text',
    'c4000000-0000-0000-0000-000000000004', current_setting('sc005.turma_a'), 'c6000000-0000-0000-0000-000000000001'),'OK'), true) is not null as attr_nova;
select pg_temp.check('C7-PROF-A2-VE-TURMA-NOVA-SO-APOS-SC004','7','prof A2',:P2,pg_temp.sql_my(),'OK','6º Ano A/SC005 Mat');
select pg_temp.check('C7-PROF-A2-REGISTRA-AULA-NA-TURMA-NOVA','7','prof A2',:P2,
  format('insert into public.registros_aula(tenant_id, turma_id, disciplina_id, professor_id, data_aula, ambiente) values (%L, %L, %L, %L, current_date, %L) returning (id is not null)::text',
    'c1000000-0000-0000-0000-000000000001', current_setting('sc005.turma_a'), 'c6000000-0000-0000-0000-000000000001', 'c4000000-0000-0000-0000-000000000004', 'SC005 QA'),
  'OK','true');

-- ---------------------------------------------------------------------------
-- Criterion 8: existing canonical assignments keep working unchanged.
-- ---------------------------------------------------------------------------
select pg_temp.check('C8-PROF-A-REGISTRA-AULA-NO-LEGADO','8','prof A',:PA,
  format('insert into public.registros_aula(tenant_id, turma_id, disciplina_id, professor_id, data_aula, ambiente) values (%L, %L, %L, %L, current_date, %L) returning (id is not null)::text',
    'c1000000-0000-0000-0000-000000000001','c7000000-0000-0000-0000-000000000001','c6000000-0000-0000-0000-000000000001','c4000000-0000-0000-0000-000000000002','SC005 QA'),
  'OK','true');
select pg_temp.check('C8-GESTOR-REVOGA-ATRIBUICAO-LEGADO','8','gestor A',:GA,
  format('select public.revoke_teacher_assignment(%L::uuid)::text', current_setting('sc005.attr_legacy')),'OK','true');
select pg_temp.check('C8-PROF-A-PERDE-ACESSO-APOS-REVOGACAO','8','prof A',:PA,pg_temp.sql_my(),'OK','');
select pg_temp.check('C8-GESTOR-B-NAO-ATRIBUI-NA-TURMA-DA-A','8','gestor B',:GB,
  format('select public.create_teacher_assignment(%L::uuid, %L::uuid, %L::uuid)::text',
    'd4000000-0000-0000-0000-000000000002', current_setting('sc005.turma_a'), 'c6000000-0000-0000-0000-000000000001'),
  'DENY:23514',null,'assignment fora do tenant, curso, unidade ou estado ativo');

-- ---------------------------------------------------------------------------
-- Closing a year: history kept, closed year frozen (criteria 1 and 6).
-- ---------------------------------------------------------------------------
select pg_temp.check('C1-GESTOR-A-INICIA-ANO','1','gestor A',:GA,pg_temp.sql_situacao(current_setting('sc005.ano_a'),'em_andamento'),'OK','true');
select pg_temp.check('C6-SITUACAO-NAO-RETROCEDE','6','gestor A',:GA,pg_temp.sql_situacao(current_setting('sc005.ano_a'),'planejamento'),
  'DENY:23514',null,'situacao do ano letivo so avanca (planejamento, em_andamento, encerrado)');
select pg_temp.check('C1-GESTOR-A-ENCERRA-ANO','1','gestor A',:GA,pg_temp.sql_situacao(current_setting('sc005.ano_a'),'encerrado'),'OK','true');
select pg_temp.check('C6-ANO-ENCERRADO-NAO-REABRE','6','gestor A',:GA,pg_temp.sql_situacao(current_setting('sc005.ano_a'),'em_andamento'),
  'DENY:23514',null,'ano letivo encerrado nao pode ser alterado');
select pg_temp.check('C6-ANO-ENCERRADO-SEM-NOVA-TURMA','6','gestor A',:GA,
  pg_temp.sql_turma(current_setting('sc005.ano_a'),'c5000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','7º Ano A'),
  'DENY:23514',null,'ano letivo encerrado nao aceita novas turmas');
select pg_temp.check('C6-ANO-ENCERRADO-SEM-NOVO-PERIODO','6','gestor A',:GA,
  format('insert into public.periodos_letivos(tenant_id, ano_letivo_id, ordem, nome, data_inicio, data_fim) values (%L, %L, 4, %L, %L, %L) returning id::text',
    'c1000000-0000-0000-0000-000000000001', current_setting('sc005.ano_a'), 'tardio', '2027-12-16', '2027-12-16'),
  'DENY:23514',null,'ano letivo encerrado nao aceita alteracao de periodos');
select pg_temp.check('C1-HISTORICO-CONSULTAVEL-APOS-ENCERRAR','1','gestor A',:GA,pg_temp.sql_list_anos(),'OK',
  'Ano Letivo 2027|encerrado|bimestral,Ano Letivo 2028|planejamento|semestral,Ano Letivo 2029|planejamento|trimestral');
select pg_temp.check('C1-PERIODOS-DO-ANO-ENCERRADO-CONSULTAVEIS','1','gestor A',:GA,pg_temp.sql_list_periodos(current_setting('sc005.ano_a')),'OK',
  '1:1º bimestre,2:2º bimestre,3:3º bimestre,4:4º bimestre');
select pg_temp.check('C1-TURMA-DO-ANO-ENCERRADO-CONSULTAVEL','1','gestor A',:GA,pg_temp.sql_list_turmas(current_setting('sc005.ano_a')),'OK','6º Ano A');

-- ---------------------------------------------------------------------------
-- Criterion 9: legacy classes and enrollments are intact and still manageable.
-- ---------------------------------------------------------------------------
select pg_temp.assert_state('C9-LEGADO-SEM-ANO-E-INALTERADO','9',
  current_setting('sc005.legacy_before') =
  (select md5(string_agg(to_jsonb(t)::text, '|' order by t.id)) from public.turmas t
    where t.id in ('c7000000-0000-0000-0000-000000000001','d7000000-0000-0000-0000-000000000001'))
  || ':' ||
  (select md5(string_agg(to_jsonb(m)::text, '|' order by m.id)) from public.matriculas m
    where m.tenant_id = 'c1000000-0000-0000-0000-000000000001'),
  'legacy turmas (ano_letivo_id NULL) and enrollments byte-identical after the whole flow');
select pg_temp.check('C9-GESTOR-A-AINDA-EDITA-TURMA-LEGADA','9','gestor A',:GA,
  format('update public.turmas set nome = %L, max_alunos = 30 where id = %L returning (ano_letivo_id is null)::text', 'Legado 7A (renomeada)', 'c7000000-0000-0000-0000-000000000001'),
  'OK','true');
select pg_temp.check('C9-ALUNO-A-AINDA-VE-SUA-TURMA-LEGADA','9','aluno A',:AL,
  $q$select string_agg(t.nome, ',') from public.matriculas m join public.turmas t on t.id = m.turma_id where m.usuario_id = 'c4000000-0000-0000-0000-000000000003'$q$,
  'OK','Legado 7A (renomeada)');
select pg_temp.assert_state('C9-NENHUMA-TURMA-LEGADA-VINCULADA','9',
  not exists (select 1 from public.turmas where id in ('c7000000-0000-0000-0000-000000000001','d7000000-0000-0000-0000-000000000001') and ano_letivo_id is not null),
  'no retroactive backfill');

-- ---------------------------------------------------------------------------
-- Criterion M: simultaneous calendars per offering (regular + EJA), overlap still
-- forbidden inside the same offering, tenant isolation kept.
-- ---------------------------------------------------------------------------
select set_config('sc005.ano_eja', pg_temp.check('M-GESTOR-A-CRIA-EJA-SIMULTANEO-AO-REGULAR-2028','M','gestor A',:GA,
  pg_temp.sql_ano_of('Ano Letivo 2028','2028-01-15','2028-12-20','semestral','eja'),'OK'), true) is not null as ano_eja;
select pg_temp.check('M-LISTA-REGULAR-E-EJA-NO-MESMO-PERIODO','M','gestor A',:GA,
  $q$select string_agg(nome || '|' || oferta || '|' || situacao, ',' order by oferta) from public.anos_letivos where data_inicio between '2028-01-01' and '2028-12-31'$q$,
  'OK','Ano Letivo 2028|eja|planejamento,Ano Letivo 2028|regular|planejamento');
select pg_temp.check('M-EJA-SOBREPOSTO-NA-MESMA-OFERTA','M','gestor A',:GA,
  pg_temp.sql_ano_of('EJA 2028 bis','2028-06-01','2028-12-01','semestral','eja'),
  'DENY:23514',null,'ano letivo sobreposto a outro ano letivo da mesma oferta nesta escola');
select pg_temp.check('M-REGULAR-CONTINUA-SEM-SOBREPOSICAO','M','gestor A',:GA,
  pg_temp.sql_ano_of('Regular extra','2028-03-01','2028-04-01','personalizado','regular'),
  'DENY:23514',null,'ano letivo sobreposto a outro ano letivo da mesma oferta nesta escola');
select pg_temp.check('M-NOME-DUPLICADO-NA-MESMA-OFERTA','M','gestor A',:GA,
  pg_temp.sql_ano_of(' ano letivo  2028','2030-02-01','2030-12-01','semestral','eja'),
  'DENY:23505',null,'ja existe ano letivo com este nome nesta oferta da escola');
select pg_temp.check('M-OFERTA-INVALIDA','M','gestor A',:GA,
  pg_temp.sql_ano_of('Ano X','2031-02-01','2031-12-01','semestral','xpto'),
  'DENY:22023',null,'oferta do ano letivo invalida');
select pg_temp.check('M-INSERT-DIRETO-OFERTA-FORA-DA-LISTA','M','gestor A',:GA,
  format('insert into public.anos_letivos(tenant_id, nome, data_inicio, data_fim, regime, oferta) values (%L, %L, %L, %L, %L, %L) returning id::text',
    'c1000000-0000-0000-0000-000000000001', 'Ano EJA maiusculo', '2032-02-01', '2032-12-01', 'semestral', 'EJA'),
  'DENY:23514',null,'new row for relation "anos_letivos" violates check constraint "anos_letivos_oferta_ck"');
select pg_temp.check('M-PERIODO-NO-CALENDARIO-EJA','M','gestor A',:GA,
  pg_temp.sql_periodo(current_setting('sc005.ano_eja'),1,'1º semestre EJA','2028-01-15','2028-06-30'),'OK');
select pg_temp.check('M-TURMA-EJA-COM-MESMO-NOME-CURSO-E-UNIDADE-DO-REGULAR','M','gestor A',:GA,
  pg_temp.sql_turma(current_setting('sc005.ano_eja'),'c5000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','6º Ano A'),'OK');
select pg_temp.check('M-CADA-OFERTA-COM-SUA-TURMA','M','gestor A',:GA,
  $q$select string_agg(a.oferta || ':' || t.nome, ',' order by a.oferta) from public.turmas t join public.anos_letivos a on a.id = t.ano_letivo_id where a.data_inicio between '2028-01-01' and '2028-12-31'$q$,
  'OK','eja:6º Ano A,regular:6º Ano A');
select pg_temp.check('M-GESTOR-B-CRIA-EJA-NAS-MESMAS-DATAS','M','gestor B',:GB,
  pg_temp.sql_ano_of('Ano Letivo 2028','2028-01-15','2028-12-20','semestral','eja'),'OK');
select pg_temp.check('M-GESTOR-B-NAO-VE-CALENDARIOS-DA-A','M','gestor B',:GB,
  format($q$select count(*)::text from public.anos_letivos where id in (%L, %L)$q$, current_setting('sc005.ano_eja'), current_setting('sc005.ano_a_2028')),'OK','0');
select pg_temp.check('M-GESTOR-B-NAO-CRIA-TURMA-NO-EJA-DA-A','M','gestor B',:GB,
  pg_temp.sql_turma(current_setting('sc005.ano_eja'),'d5000000-0000-0000-0000-000000000001','d2000000-0000-0000-0000-000000000001','Intrusa EJA'),
  'DENY:23514',null,'ano letivo nao encontrado nesta escola');

-- ---------------------------------------------------------------------------
-- Criterion E: controlled correction while planning; revalidation; blocked after.
-- ---------------------------------------------------------------------------
select set_config('sc005.p2029_2', (select id::text from public.periodos_letivos
  where ano_letivo_id = current_setting('sc005.ano_a_2029')::uuid and ordem = 2), true) is not null as p2029_2;
select pg_temp.check('E-GESTOR-A-CORRIGE-ANO-EM-PLANEJAMENTO','E','gestor A',:GA,
  pg_temp.sql_corrigir_ano(current_setting('sc005.ano_a_2029'),' Ano Letivo  2029 (corrigido) ','2029-01-20','2029-12-20','trimestral','regular'),'OK','true');
select pg_temp.assert_state('E-RASTRO-ANO-ATUALIZADO-POR-E-UPDATED-AT','E',
  (select a.nome = 'Ano Letivo 2029 (corrigido)' and a.data_inicio = '2029-01-20' and a.data_fim = '2029-12-20'
      and a.atualizado_por = 'c4000000-0000-0000-0000-000000000001' and a.criado_por = 'c4000000-0000-0000-0000-000000000001'
      and a.updated_at >= a.created_at
     from public.anos_letivos a where a.id = current_setting('sc005.ano_a_2029')::uuid),
  'corrected values persisted; atualizado_por from the session; criado_por unchanged');
select pg_temp.check('E-GESTOR-A-CORRIGE-PERIODO','E','gestor A',:GA,
  pg_temp.sql_corrigir_periodo(current_setting('sc005.p2029_2'),'Segundo trimestre','2029-05-20','2029-08-31'),'OK','true');
select pg_temp.assert_state('E-RASTRO-PERIODO-ATUALIZADO-POR','E',
  (select p.nome = 'Segundo trimestre' and p.data_inicio = '2029-05-20' and p.ordem = 2
      and p.atualizado_por = 'c4000000-0000-0000-0000-000000000001'
     from public.periodos_letivos p where p.id = current_setting('sc005.p2029_2')::uuid),
  'period corrected; ordem unchanged; atualizado_por from the session');
select set_config('sc005.p2029_1', pg_temp.check('E-SETUP-1-TRIMESTRE','E','gestor A',:GA,
  pg_temp.sql_periodo(current_setting('sc005.ano_a_2029'),1,'1º trimestre','2029-01-20','2029-05-10'),'OK'), true) is not null as p2029_1;
select pg_temp.check('E-CORRECAO-PERIODO-SOBREPOSTO','E','gestor A',:GA,
  pg_temp.sql_corrigir_periodo(current_setting('sc005.p2029_2'),'Segundo trimestre','2029-05-01','2029-08-31'),
  'DENY:23514',null,'periodo sobreposto a outro periodo do mesmo ano letivo');
select pg_temp.check('E-CORRECAO-PERIODO-FORA-DO-ANO','E','gestor A',:GA,
  pg_temp.sql_corrigir_periodo(current_setting('sc005.p2029_2'),'Segundo trimestre','2029-05-20','2030-01-10'),
  'DENY:23514',null,'periodo fora das datas do ano letivo');
select pg_temp.check('E-CORRECAO-PERIODO-ORDEM-INCOERENTE','E','gestor A',:GA,
  pg_temp.sql_corrigir_periodo(current_setting('sc005.p2029_1'),'1º trimestre','2029-09-01','2029-09-30'),
  'DENY:23514',null,'ordem do periodo incoerente com as datas dos demais periodos');
select pg_temp.check('E-CORRECAO-PERIODO-DATAS-INVERTIDAS','E','gestor A',:GA,
  pg_temp.sql_corrigir_periodo(current_setting('sc005.p2029_1'),'1º trimestre','2029-05-10','2029-01-20'),
  'DENY:22023',null,'datas do periodo invalidas');
select pg_temp.check('E-CORRECAO-ANO-DEIXARIA-PERIODO-FORA','E','gestor A',:GA,
  pg_temp.sql_corrigir_ano(current_setting('sc005.ano_a_2029'),'Ano Letivo 2029 (corrigido)','2029-02-01','2029-12-20','trimestral','regular'),
  'DENY:23514',null,'datas do ano letivo deixariam periodos ou turmas fora do ano');
select pg_temp.check('E-CORRECAO-ANO-DEIXARIA-TURMA-FORA','E','gestor A',:GA,
  pg_temp.sql_corrigir_ano(current_setting('sc005.ano_a_2028'),'Ano Letivo 2028','2028-02-01','2028-11-30','semestral','regular'),
  'DENY:23514',null,'datas do ano letivo deixariam periodos ou turmas fora do ano');
select pg_temp.check('E-SETUP-3-TRIMESTRE','E','gestor A',:GA,
  pg_temp.sql_periodo(current_setting('sc005.ano_a_2029'),3,'3º trimestre','2029-09-01','2029-12-20'),'OK');
select pg_temp.check('E-CORRECAO-REGIME-INCOMPATIVEL-COM-PERIODOS','E','gestor A',:GA,
  pg_temp.sql_corrigir_ano(current_setting('sc005.ano_a_2029'),'Ano Letivo 2029 (corrigido)','2029-01-20','2029-12-20','semestral','regular'),
  'DENY:23514',null,'regime incompativel com os periodos ja cadastrados');
select pg_temp.check('E-CORRECAO-OFERTA-CRIARIA-SOBREPOSICAO','E','gestor A',:GA,
  pg_temp.sql_corrigir_ano(current_setting('sc005.ano_eja'),'EJA 2028','2028-01-15','2028-12-20','semestral','regular'),
  'DENY:23514',null,'ano letivo sobreposto a outro ano letivo da mesma oferta nesta escola');
select pg_temp.check('E-CORRECAO-NOME-DUPLICADO-NA-OFERTA','E','gestor A',:GA,
  pg_temp.sql_corrigir_ano(current_setting('sc005.ano_a_2029'),'ano letivo 2028','2029-01-20','2029-12-20','trimestral','regular'),
  'DENY:23505',null,'ja existe ano letivo com este nome nesta oferta da escola');
select pg_temp.check('E-CORRECAO-OFERTA-INVALIDA','E','gestor A',:GA,
  pg_temp.sql_corrigir_ano(current_setting('sc005.ano_a_2029'),'Ano Letivo 2029 (corrigido)','2029-01-20','2029-12-20','trimestral','xpto'),
  'DENY:22023',null,'oferta do ano letivo invalida');
select pg_temp.check('E-UPDATE-DIRETO-TAMBEM-REVALIDADO','E','gestor A',:GA,
  format('update public.anos_letivos set data_inicio = %L where id = %L returning id::text', '2029-02-01', current_setting('sc005.ano_a_2029')),
  'DENY:23514',null,'datas do ano letivo deixariam periodos ou turmas fora do ano');
select pg_temp.check('E-UPDATE-DIRETO-ORDEM-NAO-CONFIGURAVEL','E','gestor A',:GA,
  format('update public.periodos_letivos set ordem = 9 where id = %L returning id::text', current_setting('sc005.p2029_2')),
  'DENY:42501',null,'permission denied for table periodos_letivos');
select pg_temp.check('E-UPDATE-DIRETO-TENANT-NAO-CONFIGURAVEL','E','gestor A',:GA,
  format('update public.anos_letivos set tenant_id = %L where id = %L returning id::text', 'd1000000-0000-0000-0000-000000000001', current_setting('sc005.ano_a_2029')),
  'DENY:42501',null,'permission denied for table anos_letivos');
-- Authorization negatives on the correction RPCs.
select pg_temp.check('E-PROFESSOR-NAO-CORRIGE-ANO','E','prof A',:PA,
  pg_temp.sql_corrigir_ano(current_setting('sc005.ano_a_2029'),'Prof','2029-01-20','2029-12-20','trimestral','regular'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('E-PROFESSOR-UPDATE-DIRETO-SEM-EFEITO','E','prof A',:PA,
  format('with x as (update public.periodos_letivos set nome = %L where id = %L returning 1) select count(*)::text from x', 'prof', current_setting('sc005.p2029_2')),
  'OK','0');
select pg_temp.check('E-ALUNO-NAO-CORRIGE-PERIODO','E','aluno A',:AL,
  pg_temp.sql_corrigir_periodo(current_setting('sc005.p2029_2'),'Aluno','2029-05-20','2029-08-31'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('E-ANON-NAO-CORRIGE-ANO','E','anon',:ANON,
  pg_temp.sql_corrigir_ano(current_setting('sc005.ano_a_2029'),'Anon','2029-01-20','2029-12-20','trimestral','regular'),
  'DENY:42501',null,'permission denied for function corrigir_ano_letivo');
select pg_temp.check('E-ANON-NAO-CORRIGE-PERIODO','E','anon',:ANON,
  pg_temp.sql_corrigir_periodo(current_setting('sc005.p2029_2'),'Anon','2029-05-20','2029-08-31'),
  'DENY:42501',null,'permission denied for function corrigir_periodo_letivo');
select pg_temp.check('E-GESTOR-B-NAO-CORRIGE-ANO-DA-A','E','gestor B',:GB,
  pg_temp.sql_corrigir_ano(current_setting('sc005.ano_a_2029'),'Intruso','2029-01-20','2029-12-20','trimestral','regular'),
  'DENY:23514',null,'ano letivo nao encontrado nesta escola');
select pg_temp.check('E-GESTOR-B-NAO-CORRIGE-PERIODO-DA-A','E','gestor B',:GB,
  pg_temp.sql_corrigir_periodo(current_setting('sc005.p2029_2'),'Intruso','2029-05-20','2029-08-31'),
  'DENY:23514',null,'periodo letivo nao encontrado nesta escola');
select pg_temp.check('E-GESTOR-B-UPDATE-DIRETO-PERIODO-DA-A-SEM-EFEITO','E','gestor B',:GB,
  format('with x as (update public.periodos_letivos set nome = %L where id = %L returning 1) select count(*)::text from x', 'intruso', current_setting('sc005.p2029_2')),
  'OK','0');
-- Unfiltered UPDATE (reads no column, so only the UPDATE policy scopes it).
do $massa$
declare v_rows bigint := -1; v_state text := '';
begin
  begin
    perform set_config('request.jwt.claim.sub', 'd3000000-0000-0000-0000-000000000001', true);
    perform set_config('request.jwt.claims', json_build_object('sub','d3000000-0000-0000-0000-000000000001','role','authenticated')::text, true);
    set local role authenticated;
    update public.periodos_letivos set nome = 'em massa';
    get diagnostics v_rows = row_count;
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate;
  end;
  reset role;
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', '', true);
  perform pg_temp.assert_state('E-GESTOR-B-UPDATE-EM-MASSA-NAO-ALCANCA-A','E',
    v_state = '' and v_rows = 0 and not exists (select 1 from public.periodos_letivos where nome = 'em massa'),
    format('unfiltered UPDATE by gestor B: rows=%s sqlstate=%s', v_rows, v_state));
end $massa$;
select pg_temp.assert_state('E-NEGATIVAS-NAO-ALTERARAM-NADA','E',
  (select p.nome = 'Segundo trimestre' and p.data_inicio = '2029-05-20' and p.data_fim = '2029-08-31'
     from public.periodos_letivos p where p.id = current_setting('sc005.p2029_2')::uuid)
  and (select a.nome = 'Ano Letivo 2029 (corrigido)' and a.oferta = 'regular' and a.regime = 'trimestral'
     from public.anos_letivos a where a.id = current_setting('sc005.ano_a_2029')::uuid),
  'denied corrections left the rows unchanged');
-- Corrections blocked once the calendar is running or closed.
select pg_temp.check('E-SETUP-INICIA-2029','E','gestor A',:GA,pg_temp.sql_situacao(current_setting('sc005.ano_a_2029'),'em_andamento'),'OK','true');
select pg_temp.check('E-EM-ANDAMENTO-BLOQUEIA-CORRECAO-DO-ANO','E','gestor A',:GA,
  pg_temp.sql_corrigir_ano(current_setting('sc005.ano_a_2029'),'Ano Letivo 2029 (outra)','2029-01-20','2029-12-20','trimestral','regular'),
  'DENY:23514',null,'ano letivo so pode ser corrigido em planejamento');
select pg_temp.check('E-EM-ANDAMENTO-BLOQUEIA-CORRECAO-DO-PERIODO','E','gestor A',:GA,
  pg_temp.sql_corrigir_periodo(current_setting('sc005.p2029_2'),'Segundo trimestre','2029-05-21','2029-08-31'),
  'DENY:23514',null,'periodo so pode ser corrigido com o ano em planejamento');
select pg_temp.check('E-EM-ANDAMENTO-BLOQUEIA-UPDATE-DIRETO','E','gestor A',:GA,
  format('update public.anos_letivos set nome = %L where id = %L returning id::text', 'Direto', current_setting('sc005.ano_a_2029')),
  'DENY:23514',null,'ano letivo so pode ser corrigido em planejamento');
select pg_temp.check('E-SETUP-ENCERRA-2029','E','gestor A',:GA,pg_temp.sql_situacao(current_setting('sc005.ano_a_2029'),'encerrado'),'OK','true');
select pg_temp.check('E-ENCERRADO-BLOQUEIA-CORRECAO-DO-ANO','E','gestor A',:GA,
  pg_temp.sql_corrigir_ano(current_setting('sc005.ano_a_2029'),'Ano Letivo 2029 (outra)','2029-01-20','2029-12-20','trimestral','regular'),
  'DENY:23514',null,'ano letivo encerrado nao pode ser alterado');
select pg_temp.check('E-ENCERRADO-BLOQUEIA-CORRECAO-DO-PERIODO','E','gestor A',:GA,
  pg_temp.sql_corrigir_periodo(current_setting('sc005.p2029_2'),'Segundo trimestre','2029-05-21','2029-08-31'),
  'DENY:23514',null,'ano letivo encerrado nao aceita alteracao de periodos');
select pg_temp.check('E-SEM-EXCLUSAO-DE-HISTORICO','E','gestor A',:GA,
  format('delete from public.periodos_letivos where id = %L returning id::text', current_setting('sc005.p2029_2')),
  'DENY:42501',null,'permission denied for table periodos_letivos');

-- ---------------------------------------------------------------------------
-- Evidence and gate.
-- ---------------------------------------------------------------------------
\echo 'SC-005 + criação de turmas (PR-PILOT-01):'
select id, criterion, actor, expected, observed, result, left(detail, 120) as detail from sc005_qa order by seq;
do $gate$
declare v_fail bigint; v_total bigint; v_crit text;
begin
  select count(*) filter (where result <> 'PASS'), count(*) into v_fail, v_total from sc005_qa;
  select string_agg(distinct criterion, ',' order by criterion) into v_crit from sc005_qa;
  if v_fail > 0 then raise exception 'SC005_PR_PILOT_01 gate: % of % checks failed', v_fail, v_total; end if;
  if v_crit <> '1,2,3,4,5,6,7,8,9,E,M' then raise exception 'SC005_PR_PILOT_01 gate: criteria covered %', v_crit; end if;
  if v_total <> 151 then raise exception 'SC005_PR_PILOT_01 gate: expected 151 checks, got %', v_total; end if;
  raise notice 'SC005_PR_PILOT_01: PASS (% checks, criteria %)', v_total, v_crit;
end $gate$;
rollback;

do $clean$
begin
  if exists (select 1 from public.tenants where id in ('c1000000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001'))
     or exists (select 1 from auth.users where email like '%@sc005qa.invalid')
     or exists (select 1 from public.anos_letivos where tenant_id in ('c1000000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001')) then
    raise exception 'SC005_PR_PILOT_01_CLEANUP: FAIL (fixtures persisted after rollback)';
  end if;
end $clean$;
\echo 'SC005_PR_PILOT_01_CLEANUP: PASS'
