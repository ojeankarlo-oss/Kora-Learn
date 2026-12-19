-- SC-011 (PILOT-READINESS-01) — teacher question/assessment flow as the UI calls it.
-- Disposable PostgreSQL only, after replay of 001–052 (no migration is changed).
-- Proves the two database conditions behind the client fix in src/lib/questoes.js:
--   (a) a teacher INSERT into questoes without criado_por is denied (RLS WITH CHECK);
--   (b) INSERT ... RETURNING by the teacher is denied even with criado_por, because the
--       SELECT policy (teacher_question_scope) re-reads the row by id in the same snapshot;
--   (c) INSERT without RETURNING followed by a separate read succeeds for the assigned
--       teacher — the path the client now uses — and nothing is relaxed for anyone else.
-- Then the rest of the SC-011 flow: assessment, link, publish, attempt, grading, grade,
-- class/tenant isolation and revocation. Two schools. ONE transaction, rolled back.
\set ON_ERROR_STOP on
begin;

create temp table q_qa (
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
  insert into q_qa(id, criterion, actor, expected, observed, result, detail)
  values (p_id, p_criterion, p_actor,
    p_expected || coalesce(' =' || p_expected_val, '') || coalesce(' msg=' || p_expected_msg, ''),
    v_observed || coalesce(' =' || r.val, ''),
    case when v_ok then 'PASS' else 'FAIL' end, r.msg);
  return r.val;
end $$;

create function pg_temp.assert_state(p_id text, p_criterion text, p_ok boolean, p_detail text) returns void
language sql as $$
  insert into q_qa(id, criterion, actor, expected, observed, result, detail)
  values (p_id, p_criterion, 'owner-state', 'TRUE', coalesce(p_ok::text, 'null'),
    case when coalesce(p_ok, false) then 'PASS' else 'FAIL' end, p_detail);
$$;

-- ---------------------------------------------------------------------------
-- Fixtures (synthetic, *.invalid). School A: course with Mat; classes 7A, 8A.
-- School B: course with Mat B; class 7B.
-- ---------------------------------------------------------------------------
insert into auth.users(id, email, email_confirmed_at) values
 ('c3000000-0000-0000-0000-000000000001','q-gestor-a@sc011qa.invalid',now()),
 ('c3000000-0000-0000-0000-000000000002','q-prof-a@sc011qa.invalid',now()),
 ('c3000000-0000-0000-0000-000000000003','q-prof-a8@sc011qa.invalid',now()),
 ('c3000000-0000-0000-0000-000000000004','q-prof-legado@sc011qa.invalid',now()),
 ('c3000000-0000-0000-0000-000000000005','q-aluno-a@sc011qa.invalid',now()),
 ('c3000000-0000-0000-0000-000000000006','q-aluno-a8@sc011qa.invalid',now()),
 ('d3000000-0000-0000-0000-000000000001','q-gestor-b@sc011qa.invalid',now()),
 ('d3000000-0000-0000-0000-000000000002','q-prof-b@sc011qa.invalid',now());
insert into public.tenants(id, nome, slug, ativo) values
 ('c1000000-0000-0000-0000-000000000001','SC011 QA Escola A','sc011-qa-escola-a',true),
 ('d1000000-0000-0000-0000-000000000001','SC011 QA Escola B','sc011-qa-escola-b',true);
insert into public.unidades(id, tenant_id, nome, ativo) values
 ('c2000000-0000-0000-0000-000000000001','c1000000-0000-0000-0000-000000000001','Sede A',true),
 ('d2000000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001','Sede B',true);
insert into public.usuarios(id, auth_user_id, tenant_id, unidade_id, perfil, nome, email, ativo) values
 ('c4000000-0000-0000-0000-000000000001','c3000000-0000-0000-0000-000000000001','c1000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','gestor','Q Gestor A','q-gestor-a@sc011qa.invalid',true),
 ('c4000000-0000-0000-0000-000000000002','c3000000-0000-0000-0000-000000000002','c1000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','professor','Q Prof A','q-prof-a@sc011qa.invalid',true),
 ('c4000000-0000-0000-0000-000000000003','c3000000-0000-0000-0000-000000000003','c1000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','professor','Q Prof A8','q-prof-a8@sc011qa.invalid',true),
 ('c4000000-0000-0000-0000-000000000004','c3000000-0000-0000-0000-000000000004','c1000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','professor','Q Prof Legado','q-prof-legado@sc011qa.invalid',true),
 ('c4000000-0000-0000-0000-000000000005','c3000000-0000-0000-0000-000000000005','c1000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','aluno','Q Aluno A','q-aluno-a@sc011qa.invalid',true),
 ('c4000000-0000-0000-0000-000000000006','c3000000-0000-0000-0000-000000000006','c1000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','aluno','Q Aluno A8','q-aluno-a8@sc011qa.invalid',true),
 ('d4000000-0000-0000-0000-000000000001','d3000000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001','d2000000-0000-0000-0000-000000000001','gestor','Q Gestor B','q-gestor-b@sc011qa.invalid',true),
 ('d4000000-0000-0000-0000-000000000002','d3000000-0000-0000-0000-000000000002','d1000000-0000-0000-0000-000000000001','d2000000-0000-0000-0000-000000000001','professor','Q Prof B','q-prof-b@sc011qa.invalid',true);
insert into public.cursos(id, tenant_id, nome, ativo) values
 ('c5000000-0000-0000-0000-000000000001','c1000000-0000-0000-0000-000000000001','Q Curso A',true),
 ('d5000000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001','Q Curso B',true);
insert into public.disciplinas(id, curso_id, tenant_id, nome, ordem) values
 ('c6000000-0000-0000-0000-000000000001','c5000000-0000-0000-0000-000000000001','c1000000-0000-0000-0000-000000000001','Q Mat',1),
 ('d6000000-0000-0000-0000-000000000001','d5000000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001','Q Mat B',1);
insert into public.turmas(id, tenant_id, curso_id, unidade_id, nome, ativa) values
 ('c7000000-0000-0000-0000-000000000001','c1000000-0000-0000-0000-000000000001','c5000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','Q 7A',true),
 ('c7000000-0000-0000-0000-000000000002','c1000000-0000-0000-0000-000000000001','c5000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','Q 8A',true),
 ('d7000000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001','d5000000-0000-0000-0000-000000000001','d2000000-0000-0000-0000-000000000001','Q 7B',true);
insert into public.matriculas(id, tenant_id, usuario_id, curso_id, turma_id, unidade_id, situacao) values
 ('c8000000-0000-0000-0000-000000000001','c1000000-0000-0000-0000-000000000001','c4000000-0000-0000-0000-000000000005','c5000000-0000-0000-0000-000000000001','c7000000-0000-0000-0000-000000000001','c2000000-0000-0000-0000-000000000001','ativa'),
 ('c8000000-0000-0000-0000-000000000002','c1000000-0000-0000-0000-000000000001','c4000000-0000-0000-0000-000000000006','c5000000-0000-0000-0000-000000000001','c7000000-0000-0000-0000-000000000002','c2000000-0000-0000-0000-000000000001','ativa');
-- Legacy link only: must grant nothing.
insert into public.professores_turmas(id, tenant_id, usuario_id, turma_id) values
 ('c9000000-0000-0000-0000-000000000001','c1000000-0000-0000-0000-000000000001','c4000000-0000-0000-0000-000000000004','c7000000-0000-0000-0000-000000000001');

\set GA '''c3000000-0000-0000-0000-000000000001'''
\set PA '''c3000000-0000-0000-0000-000000000002'''
\set P8 '''c3000000-0000-0000-0000-000000000003'''
\set PL '''c3000000-0000-0000-0000-000000000004'''
\set AA '''c3000000-0000-0000-0000-000000000005'''
\set A8 '''c3000000-0000-0000-0000-000000000006'''
\set GB '''d3000000-0000-0000-0000-000000000001'''
\set PB '''d3000000-0000-0000-0000-000000000002'''

-- criarQuestao() before/after the fix, as SQL text. `minimal` = INSERT without
-- RETURNING (supabase-js insert() without .select()); `returning` = .insert().select().
create function pg_temp.sql_questao(p_id text, p_autor text, p_modo text,
  p_tenant text default 'c1000000-0000-0000-0000-000000000001', p_disc text default 'c6000000-0000-0000-0000-000000000001',
  p_tipo text default 'objetiva', p_pontos int default 2) returns text language sql as $$
  select case p_modo
    when 'minimal' then format('with i as (insert into public.questoes(id, tenant_id, disciplina_id, enunciado, tipo, dificuldade, alternativas, resposta_correta, pontos, criado_por) values (%L, %L, %L, %L, %L, %L, %L::jsonb, %L, %s, %L)) select ''inserted''',
      p_id, p_tenant, p_disc, 'SC011 QA', p_tipo, 'facil',
      case when p_tipo = 'objetiva' then '[{"id":"a","texto":"1"},{"id":"b","texto":"2"}]' else '[]' end,
      case when p_tipo = 'objetiva' then 'b' end, p_pontos, p_autor)
    else format('insert into public.questoes(id, tenant_id, disciplina_id, enunciado, tipo, dificuldade, alternativas, resposta_correta, pontos%s) values (%L, %L, %L, %L, %L, %L, %L::jsonb, %L, %s%s) returning id::text',
      case when p_autor is null then '' else ', criado_por' end,
      p_id, p_tenant, p_disc, 'SC011 QA', p_tipo, 'facil', '[{"id":"a","texto":"1"},{"id":"b","texto":"2"}]', 'b', p_pontos,
      case when p_autor is null then '' else format(', %L', p_autor) end)
  end $$;
create function pg_temp.sql_ler_questao(p_id text) returns text language sql as $$
  select format('select count(*)::text from public.questoes where id = %L', p_id) $$;

-- ---------------------------------------------------------------------------
-- Criterion 1: question authoring by the assigned teacher.
-- ---------------------------------------------------------------------------
select set_config('q.asg_a', pg_temp.check('C1-GESTOR-ATRIBUI-PROF-A-7A-MAT','1','gestor A',:GA,
  format('select public.create_teacher_assignment(%L::uuid, %L::uuid, %L::uuid)::text','c4000000-0000-0000-0000-000000000002','c7000000-0000-0000-0000-000000000001','c6000000-0000-0000-0000-000000000001'),'OK'), true) is not null as asg_a;
select set_config('q.asg_8', pg_temp.check('C1-GESTOR-ATRIBUI-PROF-A8-8A-MAT','1','gestor A',:GA,
  format('select public.create_teacher_assignment(%L::uuid, %L::uuid, %L::uuid)::text','c4000000-0000-0000-0000-000000000003','c7000000-0000-0000-0000-000000000002','c6000000-0000-0000-0000-000000000001'),'OK'), true) is not null as asg_8;
select pg_temp.check('C1-SEM-CRIADO-POR-NEGADO','1','prof A',:PA,
  pg_temp.sql_questao('ca000000-0000-0000-0000-000000000001',null,'returning'),'DENY:42501',null,'new row violates row-level security policy for table "questoes"');
select pg_temp.check('C1-COM-CRIADO-POR-E-RETURNING-NEGADO','1','prof A',:PA,
  pg_temp.sql_questao('ca000000-0000-0000-0000-000000000002','c4000000-0000-0000-0000-000000000002','returning'),'DENY:42501',null,'new row violates row-level security policy for table "questoes"');
select pg_temp.assert_state('C1-NADA-GRAVADO-NAS-TENTATIVAS-NEGADAS','1',
  not exists (select 1 from public.questoes where id in ('ca000000-0000-0000-0000-000000000001','ca000000-0000-0000-0000-000000000002')),
  'denied inserts left no row');
select pg_temp.check('C1-OBJETIVA-SEM-RETURNING-OK','1','prof A',:PA,
  pg_temp.sql_questao('ca000000-0000-0000-0000-000000000003','c4000000-0000-0000-0000-000000000002','minimal'),'OK','inserted');
select pg_temp.check('C1-DISSERTATIVA-SEM-RETURNING-OK','1','prof A',:PA,
  pg_temp.sql_questao('ca000000-0000-0000-0000-000000000004','c4000000-0000-0000-0000-000000000002','minimal',p_tipo=>'dissertativa',p_pontos=>3),'OK','inserted');
select pg_temp.check('C1-RELEITURA-PELO-AUTOR','1','prof A',:PA,pg_temp.sql_ler_questao('ca000000-0000-0000-0000-000000000003'),'OK','1');
select pg_temp.check('C1-AUTOR-FALSO-NEGADO','1','prof A',:PA,
  pg_temp.sql_questao('ca000000-0000-0000-0000-000000000005','c4000000-0000-0000-0000-000000000003','minimal'),'DENY:42501',null,'new row violates row-level security policy for table "questoes"');
select pg_temp.check('C1-VINCULO-LEGADO-NAO-CRIA','1','prof legado',:PL,
  pg_temp.sql_questao('ca000000-0000-0000-0000-000000000006','c4000000-0000-0000-0000-000000000004','minimal'),'DENY:42501',null,'new row violates row-level security policy for table "questoes"');
select pg_temp.check('C1-ESCOLA-B-NAO-CRIA-EM-A','1','prof B',:PB,
  pg_temp.sql_questao('ca000000-0000-0000-0000-000000000007','d4000000-0000-0000-0000-000000000002','minimal'),'DENY:23514',null,'autor da questao fora do tenant');
select pg_temp.check('C1-ALUNO-NAO-CRIA','1','aluno A',:AA,
  pg_temp.sql_questao('ca000000-0000-0000-0000-000000000008','c4000000-0000-0000-0000-000000000005','minimal'),'DENY:42501',null,'new row violates row-level security policy for table "questoes"');
select pg_temp.check('C1-OUTRO-PROF-NAO-LE-QUESTAO-ALHEIA','1','prof A8',:P8,pg_temp.sql_ler_questao('ca000000-0000-0000-0000-000000000003'),'OK','0');
select pg_temp.check('C1-ALUNO-NAO-LE-GABARITO','1','aluno A',:AA,pg_temp.sql_ler_questao('ca000000-0000-0000-0000-000000000003'),'OK','0');
select pg_temp.assert_state('C1-SO-AS-DUAS-QUESTOES-DO-AUTOR','1',
  (select count(*) = 2 and bool_and(criado_por = 'c4000000-0000-0000-0000-000000000002') from public.questoes where id::text like 'ca000000-%'),
  'exactly the two minimal inserts by prof A exist');

-- ---------------------------------------------------------------------------
-- Criterion 2: assessment build + publish by the teacher (criarQuiz path).
-- ---------------------------------------------------------------------------
select pg_temp.check('C2-CRIA-AVALIACAO-7A','2','prof A',:PA,
  $q$insert into public.avaliacoes(id, tenant_id, curso_id, disciplina_id, turma_id, titulo, modo_aplicacao, regra_liberacao, intervalo_dias, tentativas_permitidas, nota_minima, quantidade_questoes, criado_por)
     values ('cb000000-0000-0000-0000-000000000001','c1000000-0000-0000-0000-000000000001','c5000000-0000-0000-0000-000000000001','c6000000-0000-0000-0000-000000000001','c7000000-0000-0000-0000-000000000001','SC011 QA prova','presencial','manual',0,1,60,2,'c4000000-0000-0000-0000-000000000002') returning situacao$q$,'OK','rascunho');
select pg_temp.check('C2-PROF-NAO-CRIA-AVALIACAO-EM-8A','2','prof A',:PA,
  $q$insert into public.avaliacoes(tenant_id, curso_id, disciplina_id, turma_id, titulo, modo_aplicacao, regra_liberacao, criado_por)
     values ('c1000000-0000-0000-0000-000000000001','c5000000-0000-0000-0000-000000000001','c6000000-0000-0000-0000-000000000001','c7000000-0000-0000-0000-000000000002','SC011 QA intrusa','presencial','manual','c4000000-0000-0000-0000-000000000002') returning id::text$q$,
  'DENY:42501',null,'new row violates row-level security policy for table "avaliacoes"');
select pg_temp.check('C2-VINCULA-QUESTOES','2','prof A',:PA,
  $q$with d as (delete from public.avaliacao_questoes where avaliacao_id = 'cb000000-0000-0000-0000-000000000001' returning 1),
          i as (insert into public.avaliacao_questoes(avaliacao_id, questao_id, ordem) values ('cb000000-0000-0000-0000-000000000001','ca000000-0000-0000-0000-000000000003',0),('cb000000-0000-0000-0000-000000000001','ca000000-0000-0000-0000-000000000004',1) returning 1)
     select count(*)::text from i$q$,'OK','2');
select pg_temp.check('C2-PUBLICA','2','prof A',:PA,
  $q$update public.avaliacoes set situacao = 'publicada' where id = 'cb000000-0000-0000-0000-000000000001' returning situacao$q$,'OK','publicada');
select pg_temp.check('C2-AUTOR-RELE-QUESTOES-VINCULADAS','2','prof A',:PA,
  $q$select count(*)::text from public.questoes where id in ('ca000000-0000-0000-0000-000000000003','ca000000-0000-0000-0000-000000000004')$q$,'OK','2');
select pg_temp.check('C2-PROF-8A-NAO-VE-PROVA-7A','2','prof A8',:P8,
  $q$select count(*)::text from public.avaliacoes where id = 'cb000000-0000-0000-0000-000000000001'$q$,'OK','0');
select pg_temp.check('C2-ESCOLA-B-NAO-VE-PROVA','2','gestor B',:GB,
  $q$select count(*)::text from public.avaliacoes where id = 'cb000000-0000-0000-0000-000000000001'$q$,'OK','0');

-- ---------------------------------------------------------------------------
-- Criterion 3: student attempt, answers and automatic grading.
-- ---------------------------------------------------------------------------
select pg_temp.check('C3-ALUNO-7A-VE-DISPONIVEL','3','aluno A',:AA,
  $q$select (coalesce((select string_agg(x::text, ',') from public.avaliacoes_disponiveis_aluno() x), '') like '%cb000000-0000-0000-0000-000000000001%')::text$q$,'OK','true');
select pg_temp.check('C3-ALUNO-8A-NAO-VE','3','aluno A8',:A8,
  $q$select (coalesce((select string_agg(x::text, ',') from public.avaliacoes_disponiveis_aluno() x), '') like '%cb000000-0000-0000-0000-000000000001%')::text$q$,'OK','false');
select pg_temp.check('C3-ALUNO-8A-NAO-INICIA','3','aluno A8',:A8,
  $q$select public.iniciar_tentativa_avaliacao('cb000000-0000-0000-0000-000000000001','c8000000-0000-0000-0000-000000000002')::text$q$,'DENY:P0001',null,'Matrícula inválida para esta avaliação');
select set_config('q.tent', pg_temp.check('C3-ALUNO-INICIA','3','aluno A',:AA,
  $q$select public.iniciar_tentativa_avaliacao('cb000000-0000-0000-0000-000000000001','c8000000-0000-0000-0000-000000000001')->>'id'$q$,'OK'), true) is not null as tent;
select pg_temp.check('C3-ALUNO-ENVIA','3','aluno A',:AA,
  format($q$select (r->>'situacao') || '|' || (r->>'nota')::numeric || '|' || (r->>'pendentes_correcao') from public.enviar_tentativa_avaliacao(%L::uuid, '[{"questao_id":"ca000000-0000-0000-0000-000000000003","alternativa_id":"b"},{"questao_id":"ca000000-0000-0000-0000-000000000004","resposta_texto":"SC011 QA"}]'::jsonb) r$q$, current_setting('q.tent')),'OK','enviada|2.00|1');
select pg_temp.check('C3-SEGUNDA-TENTATIVA-NEGADA','3','aluno A',:AA,
  $q$select public.iniciar_tentativa_avaliacao('cb000000-0000-0000-0000-000000000001','c8000000-0000-0000-0000-000000000001')::text$q$,'DENY:P0001',null,'Limite de tentativas atingido');
select pg_temp.check('C3-PROF-VE-RESPOSTAS','3','prof A',:PA,
  format('select count(*)::text from public.avaliacao_respostas where tentativa_id = %L', current_setting('q.tent')),'OK','2');
select set_config('q.resp', (select id::text from public.avaliacao_respostas where tentativa_id = current_setting('q.tent')::uuid and questao_id = 'ca000000-0000-0000-0000-000000000004'), true) is not null as resp;

-- ---------------------------------------------------------------------------
-- Criterion 4: grading authority, limits and final grade.
-- ---------------------------------------------------------------------------
select pg_temp.check('C4-PROF-8A-NAO-CORRIGE','4','prof A8',:P8,
  format('select public.corrigir_resposta_avaliacao(%L::uuid, 1, null)::text', current_setting('q.resp')),'DENY:42501',null,'Professor sem assignment exato para corrigir resposta');
select pg_temp.check('C4-PROF-LEGADO-NAO-CORRIGE','4','prof legado',:PL,
  format('select public.corrigir_resposta_avaliacao(%L::uuid, 1, null)::text', current_setting('q.resp')),'DENY:42501',null,'Professor sem assignment exato para corrigir resposta');
select pg_temp.check('C4-ESCOLA-B-NAO-CORRIGE','4','gestor B',:GB,
  format('select public.corrigir_resposta_avaliacao(%L::uuid, 1, null)::text', current_setting('q.resp')),'DENY:P0001',null,'Resposta não encontrada');
select pg_temp.check('C4-ACIMA-DO-LIMITE','4','prof A',:PA,
  format('select public.corrigir_resposta_avaliacao(%L::uuid, 3.5, null)::text', current_setting('q.resp')),'DENY:P0001',null,'Pontuação fora do limite da questão');
select pg_temp.check('C4-CORRIGE','4','prof A',:PA,
  format($q$select (r->>'situacao') || '|' || (r->>'percentual')::numeric from public.corrigir_resposta_avaliacao(%L::uuid, 2.5, 'SC011 QA') r$q$, current_setting('q.resp')),'OK','corrigida|90.00');
select pg_temp.check('C4-ALUNO-VE-NOTA','4','aluno A',:AA,
  format('select nota || ''|'' || percentual || ''|'' || aprovada || ''|'' || situacao from public.avaliacao_tentativas where id = %L', current_setting('q.tent')),'OK','4.50|90.00|true|corrigida');
select pg_temp.check('C4-ALUNO-8A-NAO-VE-NOTA','4','aluno A8',:A8,
  format('select count(*)::text from public.avaliacao_tentativas where id = %L', current_setting('q.tent')),'OK','0');

-- ---------------------------------------------------------------------------
-- Criterion 5: revocation ends the teacher's assessment authority.
-- ---------------------------------------------------------------------------
select pg_temp.check('C5-GESTOR-REVOGA','5','gestor A',:GA,
  format('select public.revoke_teacher_assignment(%L::uuid)::text', current_setting('q.asg_a')),'OK','true');
select pg_temp.check('C5-REVOGADO-NAO-VE-PROVA','5','prof A',:PA,
  $q$select count(*)::text from public.avaliacoes where id = 'cb000000-0000-0000-0000-000000000001'$q$,'OK','0');
select pg_temp.check('C5-REVOGADO-NAO-CORRIGE','5','prof A',:PA,
  format('select public.corrigir_resposta_avaliacao(%L::uuid, 3, null)::text', current_setting('q.resp')),'DENY:42501',null,'Professor sem assignment exato para corrigir resposta');
select pg_temp.check('C5-REVOGADO-NAO-CRIA-QUESTAO','5','prof A',:PA,
  pg_temp.sql_questao('ca000000-0000-0000-0000-000000000009','c4000000-0000-0000-0000-000000000002','minimal'),'DENY:42501',null,'new row violates row-level security policy for table "questoes"');

-- ---------------------------------------------------------------------------
-- Evidence and gate.
-- ---------------------------------------------------------------------------
\echo 'SC011 teacher question/assessment flow (PILOT-READINESS-01):'
select id, criterion, actor, expected, observed, result, left(detail, 120) as detail from q_qa order by seq;
do $gate$
declare v_fail bigint; v_total bigint; v_crit text;
begin
  select count(*) filter (where result <> 'PASS'), count(*) into v_fail, v_total from q_qa;
  select string_agg(distinct criterion, ',' order by criterion) into v_crit from q_qa;
  if v_fail > 0 then raise exception 'SC011_QUESTION_FLOW gate: % of % checks failed', v_fail, v_total; end if;
  if v_crit <> '1,2,3,4,5' then raise exception 'SC011_QUESTION_FLOW gate: criteria covered %', v_crit; end if;
  raise notice 'SC011_QUESTION_FLOW: PASS (% checks, criteria %)', v_total, v_crit;
end $gate$;
rollback;

do $clean$
begin
  if exists (select 1 from public.tenants where id in ('c1000000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001'))
     or exists (select 1 from auth.users where email like '%@sc011qa.invalid')
     or exists (select 1 from public.questoes where id::text like 'ca000000-%') then
    raise exception 'SC011_QUESTION_FLOW_CLEANUP: FAIL (fixtures persisted after rollback)';
  end if;
end $clean$;
\echo 'SC011_QUESTION_FLOW_CLEANUP: PASS'
