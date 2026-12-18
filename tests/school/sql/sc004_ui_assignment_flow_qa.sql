-- Issue #13 — functional/negative QA of the UI assignment flow (SC-004).
-- Disposable PostgreSQL only, after replay of 001–052. Every statement below is
-- the database call the UI makes (src/lib/api.js), executed as role
-- authenticated with the actor's JWT sub: RPCs create/revoke_teacher_assignment
-- and my_teacher_assignments, the PostgREST reads, and the teacher writes to
-- registros_aula / presencas / materiais_professor. Backend authorization is
-- what is tested: the UI filters are never trusted.
-- Two schools (A, B). Everything runs in ONE transaction that is rolled back.
\set ON_ERROR_STOP on
begin;

create temp table ui_qa (
  seq serial primary key, id text unique not null, criterion text not null, actor text not null,
  expected text not null, observed text not null, result text not null, detail text not null default ''
) on commit drop;

-- Runs p_sql as authenticated with JWT sub = p_sub. Success persists (it is the
-- UI action); an error rolls back only this subtransaction.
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

-- expected: 'OK' (optionally with an exact value) or 'DENY:<SQLSTATE>'.
-- p_expected_msg pins the exact control message (e.g. an SC-003 trigger code),
-- so an unrelated error with the same SQLSTATE is not accepted.
create function pg_temp.check(p_id text, p_criterion text, p_actor text, p_sub uuid, p_sql text,
  p_expected text, p_expected_val text default null, p_expected_msg text default null) returns text language plpgsql as $$
declare r record; v_observed text; v_ok boolean;
begin
  select * into r from pg_temp.act(p_sub, p_sql);
  v_observed := case when r.ok then 'OK' else 'DENY:' || r.state end;
  -- Every denial must pin the exact control message: an unpinned DENY fails.
  v_ok := v_observed = p_expected and (p_expected_val is null or r.val is not distinct from p_expected_val)
    and (p_expected not like 'DENY:%' or (p_expected_msg is not null and r.msg = p_expected_msg))
    and (p_expected_msg is null or r.msg = p_expected_msg);
  insert into ui_qa(id, criterion, actor, expected, observed, result, detail)
  values (p_id, p_criterion, p_actor,
    p_expected || coalesce(' =' || p_expected_val, '') || coalesce(' msg=' || p_expected_msg, ''),
    v_observed || coalesce(' =' || r.val, ''),
    case when v_ok then 'PASS' else 'FAIL' end, r.msg);
  return r.val;
end $$;

create function pg_temp.assert_state(p_id text, p_criterion text, p_ok boolean, p_detail text) returns void
language sql as $$
  insert into ui_qa(id, criterion, actor, expected, observed, result, detail)
  values (p_id, p_criterion, 'owner-state', 'TRUE', coalesce(p_ok::text, 'null'),
    case when coalesce(p_ok, false) then 'PASS' else 'FAIL' end, p_detail);
$$;

-- ---------------------------------------------------------------------------
-- Fixtures (synthetic, *.invalid). School A: courses A1 (Mat, Fis, Quim) and A2
-- (Hist); classes 7A, 8A (A1) and 9A inactive. School B: course B1 (Mat B), class 7B.
-- ---------------------------------------------------------------------------
insert into auth.users(id, email, email_confirmed_at) values
 ('e3000000-0000-0000-0000-000000000001','ui-gestor-a@sc004ui.invalid',now()),
 ('e3000000-0000-0000-0000-000000000002','ui-prof-a@sc004ui.invalid',now()),
 ('e3000000-0000-0000-0000-000000000003','ui-prof-a-legacy@sc004ui.invalid',now()),
 ('e3000000-0000-0000-0000-000000000004','ui-prof-a-inativo@sc004ui.invalid',now()),
 ('e3000000-0000-0000-0000-000000000005','ui-aluno-a@sc004ui.invalid',now()),
 ('f3000000-0000-0000-0000-000000000001','ui-gestor-b@sc004ui.invalid',now()),
 ('e3000000-0000-0000-0000-000000000006','ui-prof-transferido@sc004ui.invalid',now()),
 ('f3000000-0000-0000-0000-000000000002','ui-prof-b@sc004ui.invalid',now()),
 ('f3000000-0000-0000-0000-000000000003','ui-aluno-b@sc004ui.invalid',now());
insert into public.tenants(id, nome, slug, ativo) values
 ('e1000000-0000-0000-0000-000000000001','UI QA Escola A','ui-qa-escola-a',true),
 ('f1000000-0000-0000-0000-000000000001','UI QA Escola B','ui-qa-escola-b',true);
insert into public.unidades(id, tenant_id, nome, ativo) values
 ('e2000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','Sede A',true),
 ('f2000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001','Sede B',true);
insert into public.usuarios(id, auth_user_id, tenant_id, unidade_id, perfil, nome, email, ativo) values
 ('e4000000-0000-0000-0000-000000000001','e3000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','gestor','UI Gestor A','ui-gestor-a@sc004ui.invalid',true),
 ('e4000000-0000-0000-0000-000000000002','e3000000-0000-0000-0000-000000000002','e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','professor','UI Prof A','ui-prof-a@sc004ui.invalid',true),
 ('e4000000-0000-0000-0000-000000000003','e3000000-0000-0000-0000-000000000003','e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','professor','UI Prof A legado','ui-prof-a-legacy@sc004ui.invalid',true),
 ('e4000000-0000-0000-0000-000000000004','e3000000-0000-0000-0000-000000000004','e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','professor','UI Prof A inativo','ui-prof-a-inativo@sc004ui.invalid',false),
 ('e4000000-0000-0000-0000-000000000005','e3000000-0000-0000-0000-000000000005','e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','aluno','UI Aluno A','ui-aluno-a@sc004ui.invalid',true),
 ('f4000000-0000-0000-0000-000000000001','f3000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001','f2000000-0000-0000-0000-000000000001','gestor','UI Gestor B','ui-gestor-b@sc004ui.invalid',true),
 ('e4000000-0000-0000-0000-000000000006','e3000000-0000-0000-0000-000000000006','e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','professor','UI Prof Transferido','ui-prof-transferido@sc004ui.invalid',true),
 ('f4000000-0000-0000-0000-000000000002','f3000000-0000-0000-0000-000000000002','f1000000-0000-0000-0000-000000000001','f2000000-0000-0000-0000-000000000001','professor','UI Prof B','ui-prof-b@sc004ui.invalid',true),
 ('f4000000-0000-0000-0000-000000000003','f3000000-0000-0000-0000-000000000003','f1000000-0000-0000-0000-000000000001','f2000000-0000-0000-0000-000000000001','aluno','UI Aluno B','ui-aluno-b@sc004ui.invalid',true);
insert into public.cursos(id, tenant_id, nome, ativo) values
 ('e5000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','UI Curso A1',true),
 ('e5000000-0000-0000-0000-000000000002','e1000000-0000-0000-0000-000000000001','UI Curso A2',true),
 ('f5000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001','UI Curso B1',true);
insert into public.disciplinas(id, curso_id, tenant_id, nome, ordem) values
 ('e6000000-0000-0000-0000-000000000001','e5000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','UI Mat',1),
 ('e6000000-0000-0000-0000-000000000002','e5000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','UI Fis',2),
 ('e6000000-0000-0000-0000-000000000003','e5000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','UI Quim',3),
 ('e6000000-0000-0000-0000-000000000004','e5000000-0000-0000-0000-000000000002','e1000000-0000-0000-0000-000000000001','UI Hist',1),
 ('f6000000-0000-0000-0000-000000000001','f5000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001','UI Mat B',1);
insert into public.turmas(id, tenant_id, curso_id, unidade_id, nome, ativa) values
 ('e7000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','e5000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','UI 7A',true),
 ('e7000000-0000-0000-0000-000000000002','e1000000-0000-0000-0000-000000000001','e5000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','UI 8A',true),
 ('e7000000-0000-0000-0000-000000000003','e1000000-0000-0000-0000-000000000001','e5000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','UI 9A inativa',false),
 ('f7000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001','f5000000-0000-0000-0000-000000000001','f2000000-0000-0000-0000-000000000001','UI 7B',true);
insert into public.matriculas(id, tenant_id, usuario_id, curso_id, turma_id, unidade_id, situacao) values
 ('e8000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000005','e5000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','ativa'),
 ('f8000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001','f4000000-0000-0000-0000-000000000003','f5000000-0000-0000-0000-000000000001','f7000000-0000-0000-0000-000000000001','f2000000-0000-0000-0000-000000000001','ativa');
-- Legacy link only (no canonical assignment): must grant nothing.
insert into public.professores_turmas(id, tenant_id, usuario_id, turma_id) values
 ('e9000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000003','e7000000-0000-0000-0000-000000000001');

\set GA '''e3000000-0000-0000-0000-000000000001'''
\set PA '''e3000000-0000-0000-0000-000000000002'''
\set PL '''e3000000-0000-0000-0000-000000000003'''
\set GB '''f3000000-0000-0000-0000-000000000001'''
\set PB '''f3000000-0000-0000-0000-000000000002'''
\set PT '''e3000000-0000-0000-0000-000000000006'''

-- Exact UI calls (src/lib/api.js) as SQL text, parameterised by id.
create function pg_temp.sql_create(p_prof text, p_turma text, p_disc text) returns text language sql as $$
  select format('select public.create_teacher_assignment(%L::uuid, %L::uuid, %L::uuid)::text', p_prof, p_turma, p_disc) $$;
create function pg_temp.sql_revoke(p_id text) returns text language sql as $$
  select format('select public.revoke_teacher_assignment(%L::uuid)::text', p_id) $$;
create function pg_temp.sql_registro(p_turma text, p_disc text, p_prof text, p_tenant text default 'e1000000-0000-0000-0000-000000000001') returns text language sql as $$
  select format('insert into public.registros_aula(tenant_id, turma_id, disciplina_id, professor_id, data_aula, ambiente) values (%L, %L, %L, %L, current_date, %L) returning id::text',
    p_tenant, p_turma, p_disc, p_prof, 'UI QA') $$;
create function pg_temp.sql_material(p_turma text, p_disc text, p_prof text) returns text language sql as $$
  select format('insert into public.materiais_professor(tenant_id, turma_id, disciplina_id, professor_id, titulo) values (%L, %L, %L, %L, %L) returning id::text',
    'e1000000-0000-0000-0000-000000000001', p_turma, p_disc, p_prof, 'UI QA material') $$;
-- teacher_assignment_roster(id) as rendered by alunosDaAtribuicao: "aluno|turma|disciplina".
create function pg_temp.sql_roster(p_id text) returns text language sql as $$
  select format('select coalesce(string_agg(student_name || ''|'' || class_id || ''|'' || subject_id, '','' order by student_name), '''') from public.teacher_assignment_roster(%L::uuid)', p_id) $$;
-- lancarPresencas(): upsert ... select("id, usuario_id"); the UI counts what came back.
create function pg_temp.sql_presenca(p_reg text, p_aluno text, p_tenant text default 'e1000000-0000-0000-0000-000000000001') returns text language sql as $$
  select format('with x as (insert into public.presencas(tenant_id, registro_aula_id, usuario_id) values (%L, %L, %L) on conflict (registro_aula_id, usuario_id) do update set situacao = excluded.situacao returning usuario_id) select count(*)::text from x',
    p_tenant, p_reg, p_aluno) $$;
-- my_teacher_assignments() as rendered: "turma/disciplina" pairs.
create function pg_temp.sql_my() returns text language sql as $f$
  select $q$select coalesce(string_agg(class_name || '/' || subject_name, ',' order by class_name, subject_name), '') from public.my_teacher_assignments()$q$ $f$;
-- listarAtribuicoesProfessor(): active rows with the embedded names visible to the actor.
create function pg_temp.sql_list() returns text language sql as $f$
  select $q$select coalesce(string_agg(u.nome || '|' || t.nome || '|' || d.nome, ',' order by u.nome, t.nome, d.nome), '') from public.atribuicoes_academicas_professor a join public.usuarios u on u.id = a.professor_id join public.turmas t on t.id = a.turma_id join public.disciplinas d on d.id = a.disciplina_id where a.ativo$q$ $f$;

-- ---------------------------------------------------------------------------
-- Criterion 1: gestor creates (professor, turma, disciplina of the class course).
-- ---------------------------------------------------------------------------
select pg_temp.check('C1-GESTOR-LISTA-DISCIPLINAS-DO-CURSO-DA-TURMA','1','gestor A',:GA,
  $q$select string_agg(nome, ',' order by ordem) from public.disciplinas where curso_id = (select curso_id from public.turmas where id = 'e7000000-0000-0000-0000-000000000001')$q$,
  'OK','UI Mat,UI Fis,UI Quim');
select set_config('ui.a_mat', pg_temp.check('C1-GESTOR-CRIA-PROF-A-7A-MAT','1','gestor A',:GA,
  pg_temp.sql_create('e4000000-0000-0000-0000-000000000002','e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001'),'OK'), true) is not null as a_mat;
select set_config('ui.a_fis', pg_temp.check('C1-GESTOR-CRIA-PROF-A-7A-FIS','1','gestor A',:GA,
  pg_temp.sql_create('e4000000-0000-0000-0000-000000000002','e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000002'),'OK'), true) is not null as a_fis;
select pg_temp.check('C1-GESTOR-LISTA-COM-TRES-NOMES','1','gestor A',:GA,pg_temp.sql_list(),'OK','UI Prof A|UI 7A|UI Fis,UI Prof A|UI 7A|UI Mat');

-- ---------------------------------------------------------------------------
-- Criterion 2: invalid combinations are refused by the backend, nothing created.
-- ---------------------------------------------------------------------------
select pg_temp.check('C2-DUPLICADA-ATIVA','2','gestor A',:GA,
  pg_temp.sql_create('e4000000-0000-0000-0000-000000000002','e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001'),'DENY:23505',null,'duplicate key value violates unique constraint "uq_atribuicoes_academicas_professor_active"');
select pg_temp.check('C2-PROFESSOR-INATIVO','2','gestor A',:GA,
  pg_temp.sql_create('e4000000-0000-0000-0000-000000000004','e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001'),'DENY:23514',null,'assignment fora do tenant, curso, unidade ou estado ativo');
select pg_temp.check('C2-TURMA-INATIVA','2','gestor A',:GA,
  pg_temp.sql_create('e4000000-0000-0000-0000-000000000002','e7000000-0000-0000-0000-000000000003','e6000000-0000-0000-0000-000000000001'),'DENY:23514',null,'assignment fora do tenant, curso, unidade ou estado ativo');
select pg_temp.check('C2-DISCIPLINA-DE-OUTRO-CURSO','2','gestor A',:GA,
  pg_temp.sql_create('e4000000-0000-0000-0000-000000000002','e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000004'),'DENY:23514',null,'assignment fora do tenant, curso, unidade ou estado ativo');
select pg_temp.check('C2-NAO-PROFESSOR-ALUNO','2','gestor A',:GA,
  pg_temp.sql_create('e4000000-0000-0000-0000-000000000005','e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001'),'DENY:23514',null,'assignment fora do tenant, curso, unidade ou estado ativo');
select pg_temp.assert_state('C2-NADA-CRIADO-ALEM-DAS-DUAS','2',
  (select count(*) from public.atribuicoes_academicas_professor where tenant_id = 'e1000000-0000-0000-0000-000000000001') = 2,
  'owner count of School A assignments');

-- ---------------------------------------------------------------------------
-- Criterion 4: teacher with an active assignment works in Chamada and Materiais.
-- ---------------------------------------------------------------------------
select pg_temp.check('C4-PROF-A-VE-SO-SUAS-ATRIBUICOES','4','prof A',:PA,pg_temp.sql_my(),'OK','UI 7A/UI Fis,UI 7A/UI Mat');
select set_config('ui.reg', pg_temp.check('C4-PROF-A-REGISTRA-AULA-7A-MAT','4','prof A',:PA,
  pg_temp.sql_registro('e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000002'),'OK'), true) is not null as reg;
select pg_temp.check('C4-PROF-A-LANCA-PRESENCA','4','prof A',:PA,
  format('insert into public.presencas(tenant_id, registro_aula_id, usuario_id) values (%L, %L, %L) on conflict (registro_aula_id, usuario_id) do nothing returning id::text',
    'e1000000-0000-0000-0000-000000000001', current_setting('ui.reg'), 'e4000000-0000-0000-0000-000000000005'),'OK');
select pg_temp.check('C4-PROF-A-PUBLICA-MATERIAL-7A-MAT','4','prof A',:PA,
  pg_temp.sql_material('e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000002'),'OK');
select pg_temp.check('C4-PROF-A-NEGADO-DISCIPLINA-NAO-ATRIBUIDA','4','prof A',:PA,
  pg_temp.sql_registro('e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000003','e4000000-0000-0000-0000-000000000002'),'DENY:42501',null,'new row violates row-level security policy for table "registros_aula"');
select pg_temp.check('C4-PROF-A-NEGADO-TURMA-NAO-ATRIBUIDA','4','prof A',:PA,
  pg_temp.sql_registro('e7000000-0000-0000-0000-000000000002','e6000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000002'),'DENY:42501',null,'new row violates row-level security policy for table "registros_aula"');
select pg_temp.check('C4-PROF-A-NEGADO-MATERIAL-NAO-ATRIBUIDO','4','prof A',:PA,
  pg_temp.sql_material('e7000000-0000-0000-0000-000000000002','e6000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000002'),'DENY:42501',null,'new row violates row-level security policy for table "materiais_professor"');

-- ---------------------------------------------------------------------------
-- Criteria 3 and 5: revoke keeps history; access ends immediately.
-- ---------------------------------------------------------------------------
select pg_temp.check('C3-GESTOR-REVOGA-7A-FIS','3','gestor A',:GA,pg_temp.sql_revoke(current_setting('ui.a_fis')),'OK','true');
select pg_temp.assert_state('C3-HISTORICO-PRESERVADO-SEM-DELETE','3',
  (select not ativo and revoked_at is not null from public.atribuicoes_academicas_professor where id = current_setting('ui.a_fis')::uuid),
  'row still exists with ativo=false and revoked_at set');
select pg_temp.check('C3-LISTA-SEM-A-REVOGADA','3','gestor A',:GA,pg_temp.sql_list(),'OK','UI Prof A|UI 7A|UI Mat');
select pg_temp.check('C3-REVOGAR-DE-NOVO-RETORNA-FALSE','3','gestor A',:GA,pg_temp.sql_revoke(current_setting('ui.a_fis')),'OK','false');
select pg_temp.check('C5-PROF-A-NAO-VE-MAIS-FIS','5','prof A',:PA,pg_temp.sql_my(),'OK','UI 7A/UI Mat');
select pg_temp.check('C5-PROF-A-NEGADO-REGISTRO-APOS-REVOGACAO','5','prof A',:PA,
  pg_temp.sql_registro('e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000002','e4000000-0000-0000-0000-000000000002'),'DENY:42501',null,'new row violates row-level security policy for table "registros_aula"');
select pg_temp.check('C5-PROF-A-NEGADO-MATERIAL-APOS-REVOGACAO','5','prof A',:PA,
  pg_temp.sql_material('e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000002','e4000000-0000-0000-0000-000000000002'),'DENY:42501',null,'new row violates row-level security policy for table "materiais_professor"');
select pg_temp.check('C5-RECRIAR-APOS-REVOGACAO-PERMITIDO','3','gestor A',:GA,
  pg_temp.sql_create('e4000000-0000-0000-0000-000000000002','e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000002'),'OK');
select pg_temp.check('C5-REVOGA-A-RECRIADA','3','gestor A',:GA,
  format('select public.revoke_teacher_assignment(id)::text from public.atribuicoes_academicas_professor where ativo and disciplina_id = %L', 'e6000000-0000-0000-0000-000000000002'),'OK','true');

-- ---------------------------------------------------------------------------
-- Criterion 6: teacher without assignment sees nothing (legacy link grants nothing).
-- ---------------------------------------------------------------------------
select pg_temp.check('C6-PROF-LEGADO-SEM-ATRIBUICOES','6','prof A legado',:PL,pg_temp.sql_my(),'OK','');
select pg_temp.check('C6-PROF-LEGADO-NEGADO-REGISTRO','6','prof A legado',:PL,
  pg_temp.sql_registro('e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000003'),'DENY:42501',null,'new row violates row-level security policy for table "registros_aula"');

-- Only staff may write assignments; the RPC is the only UI path.
select pg_temp.check('C2-PROFESSOR-NAO-CRIA','2','prof A',:PA,
  pg_temp.sql_create('e4000000-0000-0000-0000-000000000002','e7000000-0000-0000-0000-000000000002','e6000000-0000-0000-0000-000000000001'),'DENY:42501',null,'staff ativo requerido');
select pg_temp.check('C3-PROFESSOR-NAO-REVOGA','3','prof A',:PA,pg_temp.sql_revoke(current_setting('ui.a_mat')),'DENY:42501',null,'staff ativo requerido');
select pg_temp.check('C2-PROFESSOR-NAO-INSERE-DIRETO','2','prof A',:PA,
  $q$insert into public.atribuicoes_academicas_professor(tenant_id, professor_id, turma_id, disciplina_id) values ('e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000002','e7000000-0000-0000-0000-000000000002','e6000000-0000-0000-0000-000000000001') returning id::text$q$,
  'DENY:42501',null,'new row violates row-level security policy for table "atribuicoes_academicas_professor"');
select pg_temp.check('C2-ANON-NAO-CRIA','2','anon',null,
  pg_temp.sql_create('e4000000-0000-0000-0000-000000000002','e7000000-0000-0000-0000-000000000002','e6000000-0000-0000-0000-000000000001'),'DENY:42501',null,'permission denied for function create_teacher_assignment');

-- ---------------------------------------------------------------------------
-- Criterion 7: School A versus School B.
-- ---------------------------------------------------------------------------
select set_config('ui.b_mat', pg_temp.check('C7-GESTOR-B-CRIA-NA-ESCOLA-B','7','gestor B',:GB,
  pg_temp.sql_create('f4000000-0000-0000-0000-000000000002','f7000000-0000-0000-0000-000000000001','f6000000-0000-0000-0000-000000000001'),'OK'), true) is not null as b_mat;
select pg_temp.check('C7-GESTOR-A-NAO-LISTA-B','7','gestor A',:GA,pg_temp.sql_list(),'OK','UI Prof A|UI 7A|UI Mat');
select pg_temp.check('C7-GESTOR-B-NAO-LISTA-A','7','gestor B',:GB,pg_temp.sql_list(),'OK','UI Prof B|UI 7B|UI Mat B');
select pg_temp.check('C7-GESTOR-A-DROPDOWN-PROFESSORES-SO-A','7','gestor A',:GA,
  $q$select string_agg(nome, ',' order by nome) from public.usuarios where perfil = 'professor' and ativo and email like '%@sc004ui.invalid'$q$,
  'OK','UI Prof A,UI Prof A legado,UI Prof Transferido');
select pg_temp.check('C7-GESTOR-A-DROPDOWN-TURMAS-SO-A','7','gestor A',:GA,
  $q$select string_agg(nome, ',' order by nome) from public.turmas where ativa and nome like 'UI %'$q$,'OK','UI 7A,UI 8A');
select pg_temp.check('C7-GESTOR-A-NAO-VE-DISCIPLINAS-DO-CURSO-B','7','gestor A',:GA,
  $q$select count(*)::text from public.disciplinas where curso_id = 'f5000000-0000-0000-0000-000000000001'$q$,'OK','0');
select pg_temp.check('C7-GESTOR-A-NAO-ATRIBUI-PROF-B','7','gestor A',:GA,
  pg_temp.sql_create('f4000000-0000-0000-0000-000000000002','e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001'),'DENY:23514',null,'assignment fora do tenant, curso, unidade ou estado ativo');
select pg_temp.check('C7-GESTOR-A-NAO-ATRIBUI-TURMA-B','7','gestor A',:GA,
  pg_temp.sql_create('e4000000-0000-0000-0000-000000000002','f7000000-0000-0000-0000-000000000001','f6000000-0000-0000-0000-000000000001'),'DENY:23514',null,'assignment fora do tenant, curso, unidade ou estado ativo');
select pg_temp.check('C7-GESTOR-A-NAO-ATRIBUI-DISCIPLINA-B','7','gestor A',:GA,
  pg_temp.sql_create('e4000000-0000-0000-0000-000000000002','e7000000-0000-0000-0000-000000000001','f6000000-0000-0000-0000-000000000001'),'DENY:23514',null,'assignment fora do tenant, curso, unidade ou estado ativo');
select pg_temp.check('C7-GESTOR-A-NAO-INSERE-DIRETO-NA-B','7','gestor A',:GA,
  $q$insert into public.atribuicoes_academicas_professor(tenant_id, professor_id, turma_id, disciplina_id) values ('f1000000-0000-0000-0000-000000000001','f4000000-0000-0000-0000-000000000002','f7000000-0000-0000-0000-000000000001','f6000000-0000-0000-0000-000000000001') returning id::text$q$,
  'DENY:42501',null,'new row violates row-level security policy for table "atribuicoes_academicas_professor"');
select pg_temp.check('C7-GESTOR-A-NAO-REVOGA-B','7','gestor A',:GA,pg_temp.sql_revoke(current_setting('ui.b_mat')),'OK','false');
select pg_temp.check('C7-GESTOR-B-NAO-REVOGA-A','7','gestor B',:GB,pg_temp.sql_revoke(current_setting('ui.a_mat')),'OK','false');
select pg_temp.assert_state('C7-AMBAS-CONTINUAM-ATIVAS','7',
  (select count(*) from public.atribuicoes_academicas_professor
    where id in (current_setting('ui.a_mat')::uuid, current_setting('ui.b_mat')::uuid) and ativo and revoked_at is null) = 2,
  'cross-tenant revoke attempts changed nothing');
select pg_temp.check('C7-PROF-B-VE-SO-B','7','prof B',:PB,pg_temp.sql_my(),'OK','UI 7B/UI Mat B');
select pg_temp.check('C7-PROF-A-NAO-VE-B','7','prof A',:PA,pg_temp.sql_my(),'OK','UI 7A/UI Mat');
-- Mixed-school rows are stopped by the SC-003 integrity triggers (23514).
select pg_temp.check('C7-PROF-B-NEGADO-REGISTRO-NA-ESCOLA-A-INTEGRIDADE','7','prof B',:PB,
  pg_temp.sql_registro('e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001','f4000000-0000-0000-0000-000000000002'),'DENY:23514',null,'SC003_R15_COURSE_MISMATCH');
select pg_temp.check('C7-PROF-B-NEGADO-MATERIAL-NA-ESCOLA-A-INTEGRIDADE','7','prof B',:PB,
  pg_temp.sql_material('e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001','f4000000-0000-0000-0000-000000000002'),'DENY:23514',null,'SC003_R20_COURSE_MISMATCH');
select pg_temp.check('C7-PROF-A-NEGADO-REGISTRO-NA-ESCOLA-B-INTEGRIDADE','7','prof A',:PA,
  pg_temp.sql_registro('f7000000-0000-0000-0000-000000000001','f6000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000002','f1000000-0000-0000-0000-000000000001'),'DENY:23514',null,'SC003_R15_COURSE_MISMATCH');
-- Consistent rows of the OTHER school, impersonating its assigned teacher. The
-- SC-003 integrity triggers run with the actor's visibility, cannot see the other
-- school's class/subject and fail closed with the exact control code.
select pg_temp.check('C7-PROF-B-SE-PASSA-POR-PROF-A-REGISTRO','7','prof B',:PB,
  pg_temp.sql_registro('e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000002'),'DENY:23514',null,'SC003_R15_COURSE_MISMATCH');
select pg_temp.check('C7-PROF-B-SE-PASSA-POR-PROF-A-MATERIAL','7','prof B',:PB,
  pg_temp.sql_material('e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000002'),'DENY:23514',null,'SC003_R20_COURSE_MISMATCH');
select pg_temp.check('C7-PROF-A-SE-PASSA-POR-PROF-B-REGISTRO','7','prof A',:PA,
  pg_temp.sql_registro('f7000000-0000-0000-0000-000000000001','f6000000-0000-0000-0000-000000000001','f4000000-0000-0000-0000-000000000002','f1000000-0000-0000-0000-000000000001'),'DENY:23514',null,'SC003_R15_COURSE_MISMATCH');
select pg_temp.assert_state('C7-NENHUMA-ESCRITA-CRUZADA-PERSISTIU','7',
  (select count(*) from public.registros_aula where ambiente = 'UI QA') = 1
  and (select count(*) from public.materiais_professor where titulo = 'UI QA material') = 1,
  'only prof A own 7A/Mat registro and material exist');

-- ---------------------------------------------------------------------------
-- Chamada (corrective patch): roster via teacher_assignment_roster, persisted
-- attendance, revocation and transfer. Criteria 4-7.
-- ---------------------------------------------------------------------------
select pg_temp.check('C4-PROF-A-NAO-LE-MATRICULAS-DIRETO','4','prof A',:PA,
  $q$select count(*)::text from public.matriculas where turma_id = 'e7000000-0000-0000-0000-000000000001'$q$,'OK','0');
select pg_temp.check('C4-PROF-A-ROSTER-DA-ATRIBUICAO','4','prof A',:PA,pg_temp.sql_roster(current_setting('ui.a_mat')),
  'OK','UI Aluno A|e7000000-0000-0000-0000-000000000001|e6000000-0000-0000-0000-000000000001');
select pg_temp.check('C4-PROF-A-PRESENCA-PERSISTIDA-COM-RETURNING','4','prof A',:PA,
  pg_temp.sql_presenca(current_setting('ui.reg'),'e4000000-0000-0000-0000-000000000005'),'OK','1');
select pg_temp.check('C4-PROF-A-PRESENCA-ALUNO-FORA-DA-TURMA-NEGADA','4','prof A',:PA,
  pg_temp.sql_presenca(current_setting('ui.reg'),'f4000000-0000-0000-0000-000000000003'),'DENY:23514',null,'SC003_R18_ENROLLMENT_MISMATCH');
select pg_temp.check('C5-ROSTER-ATRIBUICAO-REVOGADA-VAZIA','5','prof A',:PA,pg_temp.sql_roster(current_setting('ui.a_fis')),'OK','');
select pg_temp.check('C6-PROF-LEGADO-ROSTER-VAZIA','6','prof A legado',:PL,pg_temp.sql_roster(current_setting('ui.a_mat')),'OK','');
select pg_temp.check('C6-PROF-LEGADO-NAO-GRAVA-PRESENCA','6','prof A legado',:PL,
  pg_temp.sql_presenca(current_setting('ui.reg'),'e4000000-0000-0000-0000-000000000005'),
  'DENY:42501',null,'new row violates row-level security policy for table "presencas"');
select pg_temp.check('C7-PROF-B-ROSTER-DA-ESCOLA-A-VAZIA','7','prof B',:PB,pg_temp.sql_roster(current_setting('ui.a_mat')),'OK','');
select pg_temp.check('C7-PROF-B-ROSTER-PROPRIA-SO-B','7','prof B',:PB,pg_temp.sql_roster(current_setting('ui.b_mat')),
  'OK','UI Aluno B|f7000000-0000-0000-0000-000000000001|f6000000-0000-0000-0000-000000000001');
select pg_temp.check('C7-PROF-B-NAO-GRAVA-PRESENCA-NA-ESCOLA-A','7','prof B',:PB,
  pg_temp.sql_presenca(current_setting('ui.reg'),'e4000000-0000-0000-0000-000000000005'),
  'DENY:42501',null,'new row violates row-level security policy for table "presencas"');

-- Revocation cuts attendance on an already-open class record.
select set_config('ui.a_quim', pg_temp.check('C5-GESTOR-CRIA-PROF-A-7A-QUIM','5','gestor A',:GA,
  pg_temp.sql_create('e4000000-0000-0000-0000-000000000002','e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000003'),'OK'), true) is not null as a_quim;
select set_config('ui.reg_quim', pg_temp.check('C5-PROF-A-ABRE-AULA-QUIM','5','prof A',:PA,
  pg_temp.sql_registro('e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000003','e4000000-0000-0000-0000-000000000002'),'OK'), true) is not null as reg_quim;
select pg_temp.check('C5-GESTOR-REVOGA-QUIM-COM-AULA-ABERTA','5','gestor A',:GA,pg_temp.sql_revoke(current_setting('ui.a_quim')),'OK','true');
select pg_temp.check('C5-PRESENCA-APOS-REVOGACAO-NEGADA','5','prof A',:PA,
  pg_temp.sql_presenca(current_setting('ui.reg_quim'),'e4000000-0000-0000-0000-000000000005'),
  'DENY:42501',null,'new row violates row-level security policy for table "presencas"');
select pg_temp.check('C5-ROSTER-APOS-REVOGACAO-VAZIA','5','prof A',:PA,pg_temp.sql_roster(current_setting('ui.a_quim')),'OK','');
select pg_temp.assert_state('C5-SEM-PRESENCA-FALSA','5',
  (select count(*) from public.presencas where registro_aula_id = current_setting('ui.reg_quim')::uuid) = 0
  and (select count(*) from public.presencas where registro_aula_id = current_setting('ui.reg')::uuid) = 1,
  'only the authorized attendance row exists');

-- Teacher transferred from School A to School B while an A assignment was still
-- active (a login maps to one usuarios row; the transfer is done by the owner,
-- not by the UI). my_teacher_assignments and the roster must not leak School A.
select set_config('ui.a_tr', pg_temp.check('C7-GESTOR-A-ATRIBUI-PROF-QUE-SERA-TRANSFERIDO','7','gestor A',:GA,
  pg_temp.sql_create('e4000000-0000-0000-0000-000000000006','e7000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001'),'OK'), true) is not null as a_tr;
select pg_temp.check('C7-PROF-T-ANTES-DA-TRANSFERENCIA-VE-A','7','prof transferido',:PT,pg_temp.sql_my(),'OK','UI 7A/UI Mat');
-- Positive control: before the transfer the same roster call returns School A
-- students, so the empty result after the transfer is caused by the tenant rule.
select pg_temp.check('C7-PROF-T-ANTES-DA-TRANSFERENCIA-ROSTER-A','7','prof transferido',:PT,pg_temp.sql_roster(current_setting('ui.a_tr')),
  'OK','UI Aluno A|e7000000-0000-0000-0000-000000000001|e6000000-0000-0000-0000-000000000001');
update public.usuarios
   set tenant_id = 'f1000000-0000-0000-0000-000000000001', unidade_id = 'f2000000-0000-0000-0000-000000000001'
 where id = 'e4000000-0000-0000-0000-000000000006';
select pg_temp.assert_state('C7-TRANSFERENCIA-COM-ATRIBUICAO-A-AINDA-ATIVA','7',
  (select a.ativo and u.tenant_id <> a.tenant_id from public.atribuicoes_academicas_professor a
     join public.usuarios u on u.id = a.professor_id where a.id = current_setting('ui.a_tr')::uuid),
  'fixture: user now in School B, School A assignment still active');
select pg_temp.check('C7-PROF-TRANSFERIDO-NAO-VE-ATRIBUICAO-DA-ESCOLA-A','7','prof transferido',:PT,pg_temp.sql_my(),'OK','');
select pg_temp.check('C7-PROF-TRANSFERIDO-ROSTER-DA-ESCOLA-A-VAZIA','7','prof transferido',:PT,pg_temp.sql_roster(current_setting('ui.a_tr')),'OK','');

-- ---------------------------------------------------------------------------
-- Evidence and gate.
-- ---------------------------------------------------------------------------
\echo 'SC004 UI assignment flow (Issue #13):'
select id, criterion, actor, expected, observed, result, left(detail, 120) as detail from ui_qa order by seq;
do $gate$
declare v_fail bigint; v_total bigint; v_crit text;
begin
  select count(*) filter (where result <> 'PASS'), count(*) into v_fail, v_total from ui_qa;
  select string_agg(distinct criterion, ',' order by criterion) into v_crit from ui_qa;
  if v_fail > 0 then raise exception 'SC004_UI_FLOW gate: % of % checks failed', v_fail, v_total; end if;
  if v_crit <> '1,2,3,4,5,6,7' then raise exception 'SC004_UI_FLOW gate: criteria covered %', v_crit; end if;
  raise notice 'SC004_UI_FLOW: PASS (% checks, criteria %)', v_total, v_crit;
end $gate$;
rollback;

do $clean$
begin
  if exists (select 1 from public.tenants where id in ('e1000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001'))
     or exists (select 1 from auth.users where email like '%@sc004ui.invalid')
     or exists (select 1 from public.atribuicoes_academicas_professor where tenant_id in ('e1000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001')) then
    raise exception 'SC004_UI_FLOW_CLEANUP: FAIL (fixtures persisted after rollback)';
  end if;
end $clean$;
\echo 'SC004_UI_FLOW_CLEANUP: PASS'
