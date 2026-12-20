-- PKG-2 — functional/negative QA of SC-009 (cadastro de estudantes e matrícula oficial).
-- Disposable PostgreSQL only, after replay of 001–055. Every call is the database call
-- the UI makes (src/lib/apiMatriculas.js), executed as role authenticated (or anon) with
-- the actor's JWT sub. Two schools (A, B). ONE transaction, rolled back and verified.
-- The two-session race for the last seat is in tests/school/sc009-concorrencia.sh.
-- Criteria:
--   1 gestão cadastra estudante (perfil aluno, escola da sessão) com convite seguro
--   2 matrícula oficial: escola, curso, turma, unidade e ano letivo vindos da turma; ativa
--   3 duplicidade bloqueada (mesma turma; mesmo curso e ano letivo; escrita direta)
--   4 capacidade: turma lotada recusa (RPC, escrita direta, reativação, troca de turma)
--   5 isolamento entre escolas (RPC, escrita direta, ano letivo forjado, leitura)
--   6 autorização: professor, aluno, responsável e anon não cadastram nem matriculam
--   7 estado acadêmico: turma inativa, ano encerrado, turma legada sem ano, estudante inválido
--   8 legado preservado: matrículas antigas intactas; fluxos antigos seguem funcionando
\set ON_ERROR_STOP on
begin;

create temp table sc009_qa (
  seq serial primary key, id text unique not null, criterion text not null, actor text not null,
  expected text not null, observed text not null, result text not null, detail text not null default ''
) on commit drop;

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

-- 'OK' (optionally with exact value) or 'DENY:<SQLSTATE>' with the exact control message.
create function pg_temp.check(p_id text, p_criterion text, p_actor text, p_sub uuid, p_sql text,
  p_expected text, p_expected_val text default null, p_expected_msg text default null) returns text language plpgsql as $$
declare r record; v_observed text; v_ok boolean;
begin
  select * into r from pg_temp.act(p_sub, p_sql);
  v_observed := case when r.ok then 'OK' else 'DENY:' || r.state end;
  v_ok := v_observed = p_expected and (p_expected_val is null or r.val is not distinct from p_expected_val)
    and (p_expected not like 'DENY:%' or (p_expected_msg is not null and r.msg = p_expected_msg))
    and (p_expected_msg is null or r.msg = p_expected_msg);
  insert into sc009_qa(id, criterion, actor, expected, observed, result, detail)
  values (p_id, p_criterion, p_actor,
    p_expected || coalesce(' =' || p_expected_val, '') || coalesce(' msg=' || p_expected_msg, ''),
    v_observed || coalesce(' =' || r.val, ''),
    case when v_ok then 'PASS' else 'FAIL' end, r.msg);
  return r.val;
end $$;

create function pg_temp.assert_state(p_id text, p_criterion text, p_ok boolean, p_detail text) returns void
language sql as $$
  insert into sc009_qa(id, criterion, actor, expected, observed, result, detail)
  values (p_id, p_criterion, 'owner-state', 'TRUE', coalesce(p_ok::text, 'null'),
    case when coalesce(p_ok, false) then 'PASS' else 'FAIL' end, p_detail);
$$;

-- ---------------------------------------------------------------------------
-- Fixtures (synthetic, *.invalid). School A: unit, course C1 (subject), course C0
-- (inactive), open year 2027 (regular) with classes T1 (cap 2), T2 (same course,
-- no cap), TI (inactive), closed year 2026 with TE, legacy class TL (no year, cap 1)
-- holding one legacy enrollment. School B: unit, course, open year, class TB.
-- ---------------------------------------------------------------------------
insert into auth.users(id, email, email_confirmed_at) values
 ('e3000000-0000-0000-0000-000000000001','sc009-gestor-a@sc009qa.invalid',now()),
 ('e3000000-0000-0000-0000-000000000002','sc009-prof-a@sc009qa.invalid',now()),
 ('e3000000-0000-0000-0000-000000000003','sc009-aluno-legado@sc009qa.invalid',now()),
 ('e3000000-0000-0000-0000-000000000004','sc009-resp-a@sc009qa.invalid',now()),
 ('f3000000-0000-0000-0000-000000000001','sc009-gestor-b@sc009qa.invalid',now());
insert into public.tenants(id, nome, slug, ativo) values
 ('e1000000-0000-0000-0000-000000000001','SC009 QA Escola A','sc009-qa-escola-a',true),
 ('f1000000-0000-0000-0000-000000000001','SC009 QA Escola B','sc009-qa-escola-b',true);
insert into public.unidades(id, tenant_id, nome, ativo) values
 ('e2000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','Sede A',true),
 ('f2000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001','Sede B',true);
insert into public.usuarios(id, auth_user_id, tenant_id, unidade_id, perfil, nome, email, cpf, ativo) values
 ('e4000000-0000-0000-0000-000000000001','e3000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','gestor','SC009 Gestor A','sc009-gestor-a@sc009qa.invalid',null,true),
 ('e4000000-0000-0000-0000-000000000002','e3000000-0000-0000-0000-000000000002','e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','professor','SC009 Prof A','sc009-prof-a@sc009qa.invalid',null,true),
 ('e4000000-0000-0000-0000-000000000003','e3000000-0000-0000-0000-000000000003','e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','aluno','SC009 Aluno Legado','sc009-aluno-legado@sc009qa.invalid','11122233344',true),
 ('e4000000-0000-0000-0000-000000000004','e3000000-0000-0000-0000-000000000004','e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','responsavel','SC009 Resp A','sc009-resp-a@sc009qa.invalid',null,true),
 ('e4000000-0000-0000-0000-000000000005',null,'e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','aluno','SC009 Aluno Inativo','sc009-aluno-inativo@sc009qa.invalid',null,false),
 ('f4000000-0000-0000-0000-000000000001','f3000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001','f2000000-0000-0000-0000-000000000001','gestor','SC009 Gestor B','sc009-gestor-b@sc009qa.invalid',null,true),
 ('f4000000-0000-0000-0000-000000000002',null,'f1000000-0000-0000-0000-000000000001','f2000000-0000-0000-0000-000000000001','aluno','SC009 Aluno B','sc009-aluno-b@sc009qa.invalid',null,true);
insert into public.cursos(id, tenant_id, nome, ativo) values
 ('e5000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','SC009 Curso C1',true),
 ('e5000000-0000-0000-0000-000000000002','e1000000-0000-0000-0000-000000000001','SC009 Curso C0 inativo',false),
 ('f5000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001','SC009 Curso B',true);
insert into public.anos_letivos(id, tenant_id, nome, data_inicio, data_fim, regime) values
 ('e6000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','SC009 2027','2027-02-01','2027-12-15','bimestral'),
 ('e6000000-0000-0000-0000-000000000002','e1000000-0000-0000-0000-000000000001','SC009 2026','2026-02-01','2026-12-15','bimestral'),
 ('f6000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001','SC009 2027 B','2027-02-01','2027-12-15','bimestral');
insert into public.turmas(id, tenant_id, curso_id, unidade_id, ano_letivo_id, nome, max_alunos, ativa) values
 ('e7000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','e5000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001','T1 cap 2',2,true),
 ('e7000000-0000-0000-0000-000000000002','e1000000-0000-0000-0000-000000000001','e5000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001','T2 sem limite',null,true),
 ('e7000000-0000-0000-0000-000000000003','e1000000-0000-0000-0000-000000000001','e5000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001','TI inativa',null,false),
 ('e7000000-0000-0000-0000-000000000004','e1000000-0000-0000-0000-000000000001','e5000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000002','TE ano encerrado',null,true),
 ('e7000000-0000-0000-0000-000000000005','e1000000-0000-0000-0000-000000000001','e5000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001',null,'TL legada',1,true),
 ('e7000000-0000-0000-0000-000000000006','e1000000-0000-0000-0000-000000000001','e5000000-0000-0000-0000-000000000002','e2000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001','TC curso inativo',null,true),
 ('f7000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001','f5000000-0000-0000-0000-000000000001','f2000000-0000-0000-0000-000000000001','f6000000-0000-0000-0000-000000000001','TB',null,true);
update public.anos_letivos set situacao = 'encerrado' where id = 'e6000000-0000-0000-0000-000000000002';
insert into public.matriculas(id, tenant_id, usuario_id, curso_id, turma_id, unidade_id, situacao) values
 ('e8000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000003','e5000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-000000000005','e2000000-0000-0000-0000-000000000001','ativa');

\set GA '''e3000000-0000-0000-0000-000000000001'''
\set PA '''e3000000-0000-0000-0000-000000000002'''
\set AL '''e3000000-0000-0000-0000-000000000003'''
\set RA '''e3000000-0000-0000-0000-000000000004'''
\set GB '''f3000000-0000-0000-0000-000000000001'''
\set ANON 'null'

select set_config('sc009.legacy_before',
  (select md5(string_agg(to_jsonb(m)::text, '|' order by m.id)) from public.matriculas m
    where m.tenant_id in ('e1000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001')), true) is not null as legacy_snapshot;

-- Exact UI calls (src/lib/apiMatriculas.js).
create function pg_temp.sql_cad(p_nome text, p_email text, p_cpf text default null, p_unidade text default null) returns text language sql as $$
  select format('select public.cadastrar_estudante(%L, %L, %L, null, %L::uuid)::text', p_nome, p_email, p_cpf, p_unidade) $$;
create function pg_temp.sql_mat(p_aluno text, p_turma text) returns text language sql as $$
  select format('select public.matricular_estudante(%L::uuid, %L::uuid)::text', p_aluno, p_turma) $$;
create function pg_temp.sql_ins(p_tenant text, p_aluno text, p_curso text, p_turma text, p_extra text default '') returns text language sql as $$
  select format('insert into public.matriculas(tenant_id, usuario_id, curso_id, turma_id, unidade_id%s) values (%L, %L, %L, %L, %L%s) returning id::text',
    case when p_extra = '' then '' else ', ano_letivo_id' end, p_tenant, p_aluno, p_curso, p_turma,
    case when p_turma is null then null
         when p_tenant = 'e1000000-0000-0000-0000-000000000001' then 'e2000000-0000-0000-0000-000000000001'
         else 'f2000000-0000-0000-0000-000000000001' end,
    case when p_extra = '' then '' else format(', %L', p_extra) end) $$;
-- listarMatriculasDaTurma(turma): nomes dos alunos com matrícula ativa.
create function pg_temp.sql_list(p_turma text) returns text language sql as $$
  select format($q$select coalesce(string_agg(u.nome, ',' order by u.nome), '') from public.matriculas m join public.usuarios u on u.id = m.usuario_id where m.turma_id = %L and m.situacao = 'ativa'$q$, p_turma) $$;

-- ---------------------------------------------------------------------------
-- Criterion 1: management registers students (with the existing invite model).
-- ---------------------------------------------------------------------------
select set_config('sc009.e1', pg_temp.check('C1-GESTOR-A-CADASTRA-ESTUDANTE-1','1','gestor A',:GA,
  pg_temp.sql_cad('  Ana   Estudante ','Ana.Estudante@SC009qa.invalid','111.444.777-35','e2000000-0000-0000-0000-000000000001'),'OK'), true) is not null as e1;
select set_config('sc009.a1', current_setting('sc009.e1')::jsonb ->> 'aluno_id', true) is not null as a1;
select pg_temp.assert_state('C1-ESTUDANTE-PERFIL-ESCOLA-SEM-LOGIN-E-CONVITE-HASH','1',
  (select u.perfil = 'aluno' and u.tenant_id = 'e1000000-0000-0000-0000-000000000001' and u.ativo and u.auth_user_id is null
      and u.nome = 'Ana Estudante' and u.email = 'ana.estudante@sc009qa.invalid' and u.cpf = '11144477735'
      and u.unidade_id = 'e2000000-0000-0000-0000-000000000001'
     from public.usuarios u where u.id = current_setting('sc009.a1')::uuid)
  and (current_setting('sc009.e1')::jsonb ->> 'convite') ~ '^[0-9a-f]{64}$'
  and (select c.token_hash = encode(extensions.digest(current_setting('sc009.e1')::jsonb ->> 'convite', 'sha256'), 'hex')
          and c.consumed_at is null and c.expires_at > now()
         from public.usuario_vinculo_convites c where c.usuario_id = current_setting('sc009.a1')::uuid),
  'aluno created in the session school, no login, invite stored only as sha256');
select set_config('sc009.a2', (pg_temp.check('C1-GESTOR-A-CADASTRA-ESTUDANTE-2','1','gestor A',:GA,
  pg_temp.sql_cad('Bruno Estudante','bruno@sc009qa.invalid'),'OK'))::jsonb ->> 'aluno_id', true) is not null as a2;
select set_config('sc009.a3', (pg_temp.check('C1-GESTOR-A-CADASTRA-ESTUDANTE-3','1','gestor A',:GA,
  pg_temp.sql_cad('Carla Estudante','carla@sc009qa.invalid'),'OK'))::jsonb ->> 'aluno_id', true) is not null as a3;
select pg_temp.check('C1-EMAIL-DUPLICADO','1','gestor A',:GA,pg_temp.sql_cad('Outra Ana','ANA.ESTUDANTE@sc009qa.invalid'),
  'DENY:23505',null,'ja existe usuario com este email nesta escola');
select pg_temp.check('C1-CPF-DUPLICADO','1','gestor A',:GA,pg_temp.sql_cad('Gêmea','gemea@sc009qa.invalid','11144477735'),
  'DENY:23505',null,'ja existe estudante com este cpf nesta escola');
select pg_temp.check('C1-CPF-DUPLICADO-DE-ALUNO-LEGADO','1','gestor A',:GA,pg_temp.sql_cad('Homônimo','homonimo@sc009qa.invalid','111.222.333-44'),
  'DENY:23505',null,'ja existe estudante com este cpf nesta escola');
select pg_temp.check('C1-EMAIL-INVALIDO','1','gestor A',:GA,pg_temp.sql_cad('Sem email','sem-arroba'),
  'DENY:22023',null,'email do estudante invalido');
select pg_temp.check('C1-CPF-INVALIDO','1','gestor A',:GA,pg_temp.sql_cad('CPF curto','cpfcurto@sc009qa.invalid','123'),
  'DENY:22023',null,'cpf do estudante invalido');
select pg_temp.check('C1-NOME-VAZIO','1','gestor A',:GA,pg_temp.sql_cad('   ','vazio@sc009qa.invalid'),
  'DENY:22023',null,'nome do estudante invalido');
select pg_temp.check('C1-UNIDADE-DE-OUTRA-ESCOLA','1','gestor A',:GA,pg_temp.sql_cad('Unidade B','unidb@sc009qa.invalid',null,'f2000000-0000-0000-0000-000000000001'),
  'DENY:23514',null,'unidade nao encontrada ou inativa nesta escola');

-- ---------------------------------------------------------------------------
-- Criterion 2: official enrollment (everything derived from the class).
-- ---------------------------------------------------------------------------
select set_config('sc009.m1', pg_temp.check('C2-GESTOR-A-MATRICULA-ESTUDANTE-1-EM-T1','2','gestor A',:GA,
  pg_temp.sql_mat(current_setting('sc009.a1'),'e7000000-0000-0000-0000-000000000001'),'OK'), true) is not null as m1;
select pg_temp.assert_state('C2-MATRICULA-ESCOLA-CURSO-TURMA-UNIDADE-ANO-ATIVA','2',
  (select m.tenant_id = 'e1000000-0000-0000-0000-000000000001' and m.curso_id = 'e5000000-0000-0000-0000-000000000001'
      and m.turma_id = 'e7000000-0000-0000-0000-000000000001' and m.unidade_id = 'e2000000-0000-0000-0000-000000000001'
      and m.ano_letivo_id = 'e6000000-0000-0000-0000-000000000001' and m.situacao = 'ativa'
      and m.origem = 'manual' and m.data_matricula = current_date
     from public.matriculas m where m.id = current_setting('sc009.m1')::uuid),
  'school, course, class, unit and year come from the class; initial situacao ativa');
select pg_temp.check('C2-ALUNO-LEGADO-REUTILIZADO-SEM-NOVO-CADASTRO','2','gestor A',:GA,
  pg_temp.sql_mat('e4000000-0000-0000-0000-000000000003','e7000000-0000-0000-0000-000000000002'),'OK');
select pg_temp.check('C2-GESTOR-A-LISTA-T1','2','gestor A',:GA,pg_temp.sql_list('e7000000-0000-0000-0000-000000000001'),'OK','Ana Estudante');

-- ---------------------------------------------------------------------------
-- Criterion 3: duplicates are refused.
-- ---------------------------------------------------------------------------
select pg_temp.check('C3-MESMA-TURMA','3','gestor A',:GA,
  pg_temp.sql_mat(current_setting('sc009.a1'),'e7000000-0000-0000-0000-000000000001'),
  'DENY:23505',null,'estudante ja possui matricula nesta turma');
select pg_temp.check('C3-OUTRA-TURMA-MESMO-CURSO-E-ANO','3','gestor A',:GA,
  pg_temp.sql_mat(current_setting('sc009.a1'),'e7000000-0000-0000-0000-000000000002'),
  'DENY:23505',null,'estudante ja possui matricula ativa neste curso e ano letivo');
select pg_temp.check('C3-INSERT-DIRETO-DUPLICADO-BARRADO-PELO-INDICE','3','gestor A',:GA,
  pg_temp.sql_ins('e1000000-0000-0000-0000-000000000001', current_setting('sc009.a1'),'e5000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-000000000002'),
  'DENY:23505',null,'duplicate key value violates unique constraint "matriculas_ativa_aluno_curso_ano_key_sc009"');

-- ---------------------------------------------------------------------------
-- Criterion 4: capacity (T1 has 2 seats).
-- ---------------------------------------------------------------------------
select set_config('sc009.m2', pg_temp.check('C4-SEGUNDA-VAGA-OCUPADA','4','gestor A',:GA,
  pg_temp.sql_mat(current_setting('sc009.a2'),'e7000000-0000-0000-0000-000000000001'),'OK'), true) is not null as m2;
select pg_temp.check('C4-TURMA-LOTADA-RECUSA-RPC','4','gestor A',:GA,
  pg_temp.sql_mat(current_setting('sc009.a3'),'e7000000-0000-0000-0000-000000000001'),
  'DENY:23514',null,'turma sem vagas disponiveis');
select pg_temp.check('C4-TURMA-LOTADA-RECUSA-INSERT-DIRETO','4','gestor A',:GA,
  pg_temp.sql_ins('e1000000-0000-0000-0000-000000000001', current_setting('sc009.a3'),'e5000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-000000000001'),
  'DENY:23514',null,'turma sem vagas disponiveis');
select set_config('sc009.m3', pg_temp.check('C4-SETUP-ESTUDANTE-3-EM-T2','4','gestor A',:GA,
  pg_temp.sql_mat(current_setting('sc009.a3'),'e7000000-0000-0000-0000-000000000002'),'OK'), true) is not null as m3;
select pg_temp.check('C4-TROCA-PARA-TURMA-LOTADA-RECUSADA','4','gestor A',:GA,
  format('update public.matriculas set turma_id = %L where id = %L returning id::text', 'e7000000-0000-0000-0000-000000000001', current_setting('sc009.m3')),
  'DENY:23514',null,'turma sem vagas disponiveis');
-- Cancelling frees a seat (legacy atualizarSituacaoMatricula path) ...
select pg_temp.check('C4-CANCELAR-LIBERA-VAGA','4','gestor A',:GA,
  format('update public.matriculas set situacao = %L where id = %L returning situacao::text', 'cancelada', current_setting('sc009.m2')),'OK','cancelada');
select pg_temp.check('C4-TROCA-PARA-VAGA-LIBERADA','4','gestor A',:GA,
  format('update public.matriculas set turma_id = %L where id = %L returning ano_letivo_id::text', 'e7000000-0000-0000-0000-000000000001', current_setting('sc009.m3')),
  'OK','e6000000-0000-0000-0000-000000000001');
-- ... and reactivating into a full class is refused.
select pg_temp.check('C4-REATIVAR-EM-TURMA-LOTADA-RECUSADO','4','gestor A',:GA,
  format('update public.matriculas set situacao = %L where id = %L returning id::text', 'ativa', current_setting('sc009.m2')),
  'DENY:23514',null,'turma sem vagas disponiveis');
select pg_temp.assert_state('C4-NUNCA-ACIMA-DA-CAPACIDADE','4',
  (select count(*) from public.matriculas where turma_id = 'e7000000-0000-0000-0000-000000000001' and situacao = 'ativa') = 2,
  'T1 holds exactly max_alunos active enrollments');

-- ---------------------------------------------------------------------------
-- Criterion 5: tenant isolation.
-- ---------------------------------------------------------------------------
select pg_temp.check('C5-GESTOR-B-NAO-MATRICULA-ALUNO-DA-A','5','gestor B',:GB,
  pg_temp.sql_mat(current_setting('sc009.a2'),'f7000000-0000-0000-0000-000000000001'),
  'DENY:23514',null,'estudante nao encontrado ou inativo nesta escola');
select pg_temp.check('C5-GESTOR-B-NAO-USA-TURMA-DA-A','5','gestor B',:GB,
  pg_temp.sql_mat('f4000000-0000-0000-0000-000000000002','e7000000-0000-0000-0000-000000000002'),
  'DENY:23514',null,'turma nao encontrada nesta escola');
select pg_temp.check('C5-INSERT-DIRETO-COM-TENANT-A','5','gestor B',:GB,
  pg_temp.sql_ins('e1000000-0000-0000-0000-000000000001', current_setting('sc009.a2'),'e5000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-000000000002'),
  'DENY:42501',null,'escrita fora da escola da sessao');
select pg_temp.check('C5-INSERT-DIRETO-TENANT-B-NA-TURMA-DA-A','5','gestor B',:GB,
  pg_temp.sql_ins('f1000000-0000-0000-0000-000000000001','f4000000-0000-0000-0000-000000000002','f5000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-000000000002'),
  'DENY:23514',null,'matricula fora da turma/curso do tenant');  -- existing SC-004 control (042) fires first
select pg_temp.check('C5-GESTOR-B-NAO-VE-MATRICULAS-DA-A','5','gestor B',:GB,
  $q$select count(*)::text from public.matriculas where tenant_id = 'e1000000-0000-0000-0000-000000000001'$q$,'OK','0');
select pg_temp.check('C5-GESTOR-B-NAO-VE-ESTUDANTES-DA-A','5','gestor B',:GB,
  format($q$select count(*)::text from public.usuarios where id = %L$q$, current_setting('sc009.a1')),'OK','0');
select pg_temp.check('C5-GESTOR-B-MATRICULA-NA-PROPRIA-ESCOLA','5','gestor B',:GB,
  pg_temp.sql_mat('f4000000-0000-0000-0000-000000000002','f7000000-0000-0000-0000-000000000001'),'OK');
-- A forged year is overwritten by the class's year (never taken from the client).
select set_config('sc009.forjada', pg_temp.check('C5-ANO-LETIVO-FORJADO-E-IGNORADO','5','gestor A',:GA,
  pg_temp.sql_ins('e1000000-0000-0000-0000-000000000001', current_setting('sc009.a2'),'e5000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-000000000002','e6000000-0000-0000-0000-000000000002'),'OK'), true) is not null as forjada;
select pg_temp.assert_state('C5-ANO-DERIVADO-DA-TURMA','5',
  (select ano_letivo_id = 'e6000000-0000-0000-0000-000000000001' from public.matriculas where id = current_setting('sc009.forjada')::uuid),
  'ano_letivo_id forced to the class year');
select pg_temp.check('C5-ANO-DE-OUTRA-ESCOLA-NAO-GRUDA','5','gestor A',:GA,
  format('update public.matriculas set ano_letivo_id = %L where id = %L returning ano_letivo_id::text', 'f6000000-0000-0000-0000-000000000001', current_setting('sc009.forjada')),
  'OK','e6000000-0000-0000-0000-000000000001');

-- ---------------------------------------------------------------------------
-- Criterion 6: authorization (teacher, student, guardian, anon).
-- ---------------------------------------------------------------------------
select pg_temp.check('C6-PROFESSOR-NAO-CADASTRA','6','prof A',:PA,pg_temp.sql_cad('Prof cria','profcria@sc009qa.invalid'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C6-PROFESSOR-NAO-MATRICULA','6','prof A',:PA,
  pg_temp.sql_mat(current_setting('sc009.a3'),'e7000000-0000-0000-0000-000000000002'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C6-PROFESSOR-INSERT-DIRETO','6','prof A',:PA,
  pg_temp.sql_ins('e1000000-0000-0000-0000-000000000001', current_setting('sc009.a3'),'e5000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-000000000002'),
  'DENY:42501',null,'new row violates row-level security policy for table "matriculas"');
select pg_temp.check('C6-ALUNO-NAO-SE-MATRICULA','6','aluno legado',:AL,
  pg_temp.sql_mat('e4000000-0000-0000-0000-000000000003','e7000000-0000-0000-0000-000000000001'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C6-ALUNO-NAO-CADASTRA','6','aluno legado',:AL,pg_temp.sql_cad('Colega','colega@sc009qa.invalid'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C6-RESPONSAVEL-NAO-MATRICULA','6','responsável A',:RA,
  pg_temp.sql_mat(current_setting('sc009.a3'),'e7000000-0000-0000-0000-000000000002'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C6-ANON-NAO-CADASTRA','6','anon',:ANON,pg_temp.sql_cad('Anon','anon@sc009qa.invalid'),
  'DENY:42501',null,'permission denied for function cadastrar_estudante');
select pg_temp.check('C6-ANON-NAO-MATRICULA','6','anon',:ANON,
  pg_temp.sql_mat(current_setting('sc009.a3'),'e7000000-0000-0000-0000-000000000002'),
  'DENY:42501',null,'permission denied for function matricular_estudante');
-- Uniform refusal before any lookup: ids that do not exist get the same answer.
select pg_temp.check('C6-PROFESSOR-RECUSA-UNIFORME-ID-INEXISTENTE','6','prof A',:PA,
  pg_temp.sql_mat('00000000-0000-0000-0000-000000000000','00000000-0000-0000-0000-000000000000'),
  'DENY:42501',null,'gestao ativa da escola requerida');

-- ---------------------------------------------------------------------------
-- Criterion 7: academic state.
-- ---------------------------------------------------------------------------
select pg_temp.check('C7-TURMA-INATIVA','7','gestor A',:GA,
  pg_temp.sql_mat(current_setting('sc009.a2'),'e7000000-0000-0000-0000-000000000003'),
  'DENY:23514',null,'turma inativa nao aceita matricula');
select pg_temp.check('C7-ANO-ENCERRADO','7','gestor A',:GA,
  pg_temp.sql_mat(current_setting('sc009.a2'),'e7000000-0000-0000-0000-000000000004'),
  'DENY:23514',null,'ano letivo encerrado nao aceita matricula');
select pg_temp.check('C7-INSERT-DIRETO-ANO-ENCERRADO','7','gestor A',:GA,
  pg_temp.sql_ins('e1000000-0000-0000-0000-000000000001', current_setting('sc009.a2'),'e5000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-000000000004'),
  'DENY:23514',null,'ano letivo encerrado nao aceita matricula');
select pg_temp.check('C7-TURMA-LEGADA-SEM-ANO','7','gestor A',:GA,
  pg_temp.sql_mat(current_setting('sc009.a3'),'e7000000-0000-0000-0000-000000000005'),
  'DENY:23514',null,'turma sem ano letivo: matricula oficial exige turma do SC-005');
select pg_temp.check('C7-CURSO-INATIVO','7','gestor A',:GA,
  pg_temp.sql_mat(current_setting('sc009.a2'),'e7000000-0000-0000-0000-000000000006'),
  'DENY:23514',null,'curso nao encontrado ou inativo nesta escola');
select pg_temp.check('C7-ESTUDANTE-INATIVO','7','gestor A',:GA,
  pg_temp.sql_mat('e4000000-0000-0000-0000-000000000005','e7000000-0000-0000-0000-000000000002'),
  'DENY:23514',null,'estudante nao encontrado ou inativo nesta escola');
select pg_temp.check('C7-PROFESSOR-COMO-ESTUDANTE','7','gestor A',:GA,
  pg_temp.sql_mat('e4000000-0000-0000-0000-000000000002','e7000000-0000-0000-0000-000000000002'),
  'DENY:23514',null,'estudante nao encontrado ou inativo nesta escola');
select pg_temp.check('C7-INSERT-DIRETO-RESPONSAVEL-COMO-ESTUDANTE','7','gestor A',:GA,
  pg_temp.sql_ins('e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000004','e5000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-000000000002'),
  'DENY:23514',null,'estudante nao encontrado ou inativo nesta escola');
select pg_temp.check('C7-TROCAR-ESTUDANTE-POR-PROFESSOR','7','gestor A',:GA,
  format('update public.matriculas set usuario_id = %L where id = %L returning id::text', 'e4000000-0000-0000-0000-000000000002', current_setting('sc009.m3')),
  'DENY:23514',null,'estudante nao encontrado ou inativo nesta escola');

-- ---------------------------------------------------------------------------
-- Criterion 8: legacy preserved.
-- ---------------------------------------------------------------------------
select pg_temp.assert_state('C8-MATRICULA-LEGADA-INTACTA','8',
  (select md5(string_agg(to_jsonb(m)::text, '|' order by m.id)) from public.matriculas m
    where m.id = 'e8000000-0000-0000-0000-000000000001') = current_setting('sc009.legacy_before'),
  'legacy enrollment (no year) byte-identical');
select pg_temp.check('C8-FLUXO-LEGADO-SEM-TURMA-CONTINUA','8','gestor A',:GA,
  pg_temp.sql_ins('e1000000-0000-0000-0000-000000000001', current_setting('sc009.a3'),'e5000000-0000-0000-0000-000000000002', null)
    , 'OK');
select pg_temp.check('C8-LEGADO-ATUALIZA-SITUACAO','8','gestor A',:GA,
  format('update public.matriculas set situacao = %L where id = %L returning (ano_letivo_id is null)::text', 'trancada', 'e8000000-0000-0000-0000-000000000001'),'OK','true');
select pg_temp.check('C8-LEGADO-REATIVA-NA-TURMA-COM-VAGA','8','gestor A',:GA,
  format('update public.matriculas set situacao = %L where id = %L returning (ano_letivo_id is null)::text', 'ativa', 'e8000000-0000-0000-0000-000000000001'),'OK','true');
select pg_temp.check('C8-LEGADO-TAMBEM-RESPEITA-CAPACIDADE','8','gestor A',:GA,
  pg_temp.sql_ins('e1000000-0000-0000-0000-000000000001', current_setting('sc009.a2'),'e5000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-000000000005'),
  'DENY:23514',null,'turma sem vagas disponiveis');
select pg_temp.check('C8-ALUNO-VE-AS-PROPRIAS-MATRICULAS','8','aluno legado',:AL,
  $q$select string_agg(t.nome, ',' order by t.nome) from public.matriculas m join public.turmas t on t.id = m.turma_id$q$,'OK','T2 sem limite,TL legada');

-- ---------------------------------------------------------------------------
-- Evidence and gate.
-- ---------------------------------------------------------------------------
\echo 'SC-009 cadastro de estudantes e matrícula oficial (PKG-2):'
select id, criterion, actor, expected, observed, result, left(detail, 120) as detail from sc009_qa order by seq;
do $gate$
declare v_fail bigint; v_total bigint; v_crit text;
begin
  select count(*) filter (where result <> 'PASS'), count(*) into v_fail, v_total from sc009_qa;
  select string_agg(distinct criterion, ',' order by criterion) into v_crit from sc009_qa;
  if v_fail > 0 then raise exception 'SC009_PKG2 gate: % of % checks failed', v_fail, v_total; end if;
  if v_crit <> '1,2,3,4,5,6,7,8' then raise exception 'SC009_PKG2 gate: criteria covered %', v_crit; end if;
  if v_total <> 61 then raise exception 'SC009_PKG2 gate: expected 61 checks, got %', v_total; end if;
  raise notice 'SC009_PKG2: PASS (% checks, criteria %)', v_total, v_crit;
end $gate$;
rollback;

do $clean$
begin
  if exists (select 1 from public.tenants where id in ('e1000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001'))
     or exists (select 1 from auth.users where email like '%@sc009qa.invalid')
     or exists (select 1 from public.usuarios where email like '%@sc009qa.invalid') then
    raise exception 'SC009_PKG2_CLEANUP: FAIL (fixtures persisted after rollback)';
  end if;
end $clean$;
\echo 'SC009_PKG2_CLEANUP: PASS'
