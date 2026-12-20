-- PKG-1 — functional/negative QA of SC-008 (responsáveis). Disposable PostgreSQL only,
-- after replay of 001–054. Every call below is the database call the UI makes
-- (src/lib/apiResponsaveis.js), executed as role authenticated (or anon) with the
-- actor's JWT sub. Backend authorization is what is tested; UI filters are never trusted.
-- Two schools (A, B). Everything runs in ONE transaction that is rolled back.
-- Criteria (PKG-1 authorization, decision by decision):
--   1 gestão cria responsável (perfil, escola da sessão) e convite seguro
--   2 vínculos explícitos responsável ↔ aluno ↔ escola; parentescos fechados
--   3 isolamento entre escolas (gestão, escrita direta, update em massa, FK composta)
--   4 professor não vê responsáveis nem vínculos; aluno não cria
--   5 aluno e anon não criam/alteram; responsável não escreve nada
--   6 responsável só acessa alunos autorizados (portal: matrícula, presença,
--     registro de aula, tentativa, frequência, dados do aluno)
--   7 revogação pela gestão: histórico preservado, imutável, acesso cai na hora
--   8 dados legados intactos
--   H convite de ativação: hash, expiração, uso único, e-mail do cadastro, login individual
--   9 (reaudit P1) autorização contínua com os MESMOS IDs: responsável→professor,
--     aluno ativo→inativo, responsável inativo, aluno inativo e revogação; consultas diretas
--  10 (reaudit P2) ordem das verificações: ator não autorizado recebe recusa uniforme
--     ANTES de qualquer lookup (ids inexistentes, de outro perfil, inativos ou de outra escola)
\set ON_ERROR_STOP on
begin;

create temp table sc008_qa (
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

create function pg_temp.check(p_id text, p_criterion text, p_actor text, p_sub uuid, p_sql text,
  p_expected text, p_expected_val text default null, p_expected_msg text default null) returns text language plpgsql as $$
declare r record; v_observed text; v_ok boolean;
begin
  select * into r from pg_temp.act(p_sub, p_sql);
  v_observed := case when r.ok then 'OK' else 'DENY:' || r.state end;
  v_ok := v_observed = p_expected and (p_expected_val is null or r.val is not distinct from p_expected_val)
    and (p_expected not like 'DENY:%' or (p_expected_msg is not null and r.msg = p_expected_msg))
    and (p_expected_msg is null or r.msg = p_expected_msg);
  insert into sc008_qa(id, criterion, actor, expected, observed, result, detail)
  values (p_id, p_criterion, p_actor,
    p_expected || coalesce(' =' || p_expected_val, '') || coalesce(' msg=' || p_expected_msg, ''),
    v_observed || coalesce(' =' || r.val, ''),
    case when v_ok then 'PASS' else 'FAIL' end, r.msg);
  return r.val;
end $$;

create function pg_temp.assert_state(p_id text, p_criterion text, p_ok boolean, p_detail text) returns void
language sql as $$
  insert into sc008_qa(id, criterion, actor, expected, observed, result, detail)
  values (p_id, p_criterion, 'owner-state', 'TRUE', coalesce(p_ok::text, 'null'),
    case when coalesce(p_ok, false) then 'PASS' else 'FAIL' end, p_detail);
$$;

-- ---------------------------------------------------------------------------
-- Fixtures (synthetic, *.invalid). School A: gestor, professor (assigned to 7A),
-- students A1 (7A), A2 (7A), A3 (7B), three responsáveis (RP1 and RP2 with their
-- own individual logins, RP-inativo without). School B: gestor, responsável,
-- student. Attendance on 7A (A1, A2) and 7B (A3); one assessment attempt each.
-- ---------------------------------------------------------------------------
insert into auth.users(id, email, email_confirmed_at) values
 ('e3000000-0000-0000-0000-000000000001','sc008-gestor-a@sc008qa.invalid',now()),
 ('e3000000-0000-0000-0000-000000000002','sc008-prof-a@sc008qa.invalid',now()),
 ('e3000000-0000-0000-0000-000000000003','sc008-aluno-a1@sc008qa.invalid',now()),
 ('e3000000-0000-0000-0000-000000000005','sc008-aluno-a2@sc008qa.invalid',now()),
 ('e3000000-0000-0000-0000-000000000006','sc008-aluno-a3@sc008qa.invalid',now()),
 ('e3000000-0000-0000-0000-000000000007','sc008-rp1@sc008qa.invalid',now()),
 ('e3000000-0000-0000-0000-000000000008','sc008-rp2@sc008qa.invalid',now()),
 ('f3000000-0000-0000-0000-000000000001','sc008-gestor-b@sc008qa.invalid',now()),
 ('f3000000-0000-0000-0000-000000000002','sc008-rpb@sc008qa.invalid',now()),
 ('f3000000-0000-0000-0000-000000000003','sc008-aluno-b@sc008qa.invalid',now());
insert into public.tenants(id, nome, slug, ativo) values
 ('e1000000-0000-0000-0000-000000000001','SC008 QA Escola A','sc008-qa-escola-a',true),
 ('f1000000-0000-0000-0000-000000000001','SC008 QA Escola B','sc008-qa-escola-b',true);
insert into public.unidades(id, tenant_id, nome, ativo) values
 ('e2000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','Sede A',true),
 ('f2000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001','Sede B',true);
insert into public.usuarios(id, auth_user_id, tenant_id, unidade_id, perfil, nome, email, ativo) values
 ('e4000000-0000-0000-0000-000000000001','e3000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','gestor','SC008 Gestor A','sc008-gestor-a@sc008qa.invalid',true),
 ('e4000000-0000-0000-0000-000000000002','e3000000-0000-0000-0000-000000000002','e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','professor','SC008 Prof A','sc008-prof-a@sc008qa.invalid',true),
 ('e4000000-0000-0000-0000-000000000003','e3000000-0000-0000-0000-000000000003','e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','aluno','SC008 Aluno A1','sc008-aluno-a1@sc008qa.invalid',true),
 ('e4000000-0000-0000-0000-000000000005','e3000000-0000-0000-0000-000000000005','e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','aluno','SC008 Aluno A2','sc008-aluno-a2@sc008qa.invalid',true),
 ('e4000000-0000-0000-0000-000000000006','e3000000-0000-0000-0000-000000000006','e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','aluno','SC008 Aluno A3','sc008-aluno-a3@sc008qa.invalid',true),
 ('e4000000-0000-0000-0000-000000000007','e3000000-0000-0000-0000-000000000007','e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','responsavel','SC008 Responsavel RP1','sc008-rp1@sc008qa.invalid',true),
 ('e4000000-0000-0000-0000-000000000008','e3000000-0000-0000-0000-000000000008','e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','responsavel','SC008 Responsavel RP2','sc008-rp2@sc008qa.invalid',true),
 ('e4000000-0000-0000-0000-000000000009',null,'e1000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','responsavel','SC008 Responsavel inativo','sc008-rpinativo@sc008qa.invalid',false),
 ('f4000000-0000-0000-0000-000000000001','f3000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001','f2000000-0000-0000-0000-000000000001','gestor','SC008 Gestor B','sc008-gestor-b@sc008qa.invalid',true),
 ('f4000000-0000-0000-0000-000000000002','f3000000-0000-0000-0000-000000000002','f1000000-0000-0000-0000-000000000001','f2000000-0000-0000-0000-000000000001','responsavel','SC008 Responsavel B','sc008-rpb@sc008qa.invalid',true),
 ('f4000000-0000-0000-0000-000000000003','f3000000-0000-0000-0000-000000000003','f1000000-0000-0000-0000-000000000001','f2000000-0000-0000-0000-000000000001','aluno','SC008 Aluno B','sc008-aluno-b@sc008qa.invalid',true);
insert into public.cursos(id, tenant_id, nome, ativo) values
 ('e5000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','SC008 Curso A',true),
 ('f5000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001','SC008 Curso B',true);
insert into public.disciplinas(id, curso_id, tenant_id, nome, ordem) values
 ('e6000000-0000-0000-0000-000000000001','e5000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','SC008 Mat',1),
 ('f6000000-0000-0000-0000-000000000001','f5000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001','SC008 Mat B',1);
insert into public.turmas(id, tenant_id, curso_id, unidade_id, nome, ativa) values
 ('e7000000-0000-0000-0000-00000000000a','e1000000-0000-0000-0000-000000000001','e5000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','SC008 7A',true),
 ('e7000000-0000-0000-0000-00000000000b','e1000000-0000-0000-0000-000000000001','e5000000-0000-0000-0000-000000000001','e2000000-0000-0000-0000-000000000001','SC008 7B',true),
 ('f7000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001','f5000000-0000-0000-0000-000000000001','f2000000-0000-0000-0000-000000000001','SC008 7B',true);
insert into public.matriculas(id, tenant_id, usuario_id, curso_id, turma_id, unidade_id, situacao) values
 ('e8000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000003','e5000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-00000000000a','e2000000-0000-0000-0000-000000000001','ativa'),
 ('e8000000-0000-0000-0000-000000000002','e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000005','e5000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-00000000000a','e2000000-0000-0000-0000-000000000001','ativa'),
 ('e8000000-0000-0000-0000-000000000003','e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000006','e5000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-00000000000b','e2000000-0000-0000-0000-000000000001','ativa');
insert into public.avaliacoes(id, tenant_id, curso_id, disciplina_id, turma_id, titulo, situacao, criado_por) values
 ('e9000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','e5000000-0000-0000-0000-000000000001','e6000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-00000000000a','SC008 Prova 1','publicada','e4000000-0000-0000-0000-000000000002');

\set GA '''e3000000-0000-0000-0000-000000000001'''
\set PA '''e3000000-0000-0000-0000-000000000002'''
\set AL1 '''e3000000-0000-0000-0000-000000000003'''
\set AL2 '''e3000000-0000-0000-0000-000000000005'''
\set AL3 '''e3000000-0000-0000-0000-000000000006'''
\set RP1 '''e3000000-0000-0000-0000-000000000007'''
\set RP2 '''e3000000-0000-0000-0000-000000000008'''
\set GB '''f3000000-0000-0000-0000-000000000001'''
\set RB '''f3000000-0000-0000-0000-000000000002'''
\set ANON 'null'
\set MAR '''e3000000-0000-0000-0000-00000000000a'''
\set OUT '''e3000000-0000-0000-0000-00000000000b'''
\set PEN '''e3000000-0000-0000-0000-00000000000c'''
\set CON '''e3000000-0000-0000-0000-00000000000d'''

-- Criterion 8 snapshot (enrollments, attendance, users) before any SC-008 use.
\o /dev/null
select set_config('sc008.legacy_before',
  (select md5(string_agg(to_jsonb(m)::text, '|' order by m.id)) from public.matriculas m
    where m.tenant_id in ('e1000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001'))
  || ':' ||
  (select md5(string_agg(to_jsonb(u)::text, '|' order by u.id)) from public.usuarios u
    where u.tenant_id in ('e1000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001')), true) is not null as legacy_snapshot;
\o

-- Exact UI calls (src/lib/apiResponsaveis.js) as SQL text.
create function pg_temp.sql_criar_responsavel(p_nome text, p_email text, p_cpf text default null,
  p_telefone text default null, p_unidade text default null) returns text language sql as $$
  select format('select public.criar_responsavel(%L, %L, %L, %L, %L::uuid)::text', p_nome, p_email, p_cpf, p_telefone, p_unidade) $$;
create function pg_temp.sql_vinculo(p_resp text, p_aluno text, p_parentesco text,
  p_principal boolean default false, p_retirar boolean default false) returns text language sql as $$
  select format('select public.criar_vinculo_responsavel(%L::uuid, %L::uuid, %L, %s, %s)::text', p_resp, p_aluno, p_parentesco, coalesce(p_principal::text, 'false'), coalesce(p_retirar::text, 'false')) $$;
create function pg_temp.sql_atualizar(p_vinculo text, p_parentesco text, p_principal boolean, p_retirar boolean) returns text language sql as $$
  select format('select public.atualizar_vinculo_responsavel(%L::uuid, %L, %s, %s)::text', p_vinculo, p_parentesco, coalesce(p_principal::text, 'false'), coalesce(p_retirar::text, 'false')) $$;
create function pg_temp.sql_revogar(p_vinculo text, p_motivo text) returns text language sql as $$
  select format('select public.revogar_vinculo_responsavel(%L::uuid, %L)::text', p_vinculo, p_motivo) $$;
-- listarVinculosDaEscola(): "aluno|parentesco|principal|retirar|ativo" visible to the actor.
create function pg_temp.sql_list_vinculos() returns text language sql as $f$
  select $q$select coalesce(string_agg(u.nome || '|' || v.parentesco || '|' || v.principal || '|' || v.autorizado_retirar || '|' || v.ativo, ',' order by u.nome, v.created_at), '') from public.vinculos_responsavel_aluno v join public.usuarios u on u.id = v.aluno_id$q$ $f$;
-- Portal of the responsável (ResponsavelApp.jsx).
create function pg_temp.sql_meus_alunos() returns text language sql as $f$
  select $q$select coalesce(string_agg(u.nome, ',' order by u.nome), '') from public.usuarios u where u.id <> public.current_usuario_id()$q$ $f$;
create function pg_temp.sql_matriculas() returns text language sql as $f$
  select $q$select coalesce(string_agg(u.nome || '|' || t.nome || '|' || m.situacao, ',' order by u.nome), '') from public.matriculas m join public.usuarios u on u.id = m.usuario_id join public.turmas t on t.id = m.turma_id$q$ $f$;
create function pg_temp.sql_presencas() returns text language sql as $f$
  select $q$select coalesce(string_agg(u.nome || '|' || p.situacao || '|' || ra.data_aula, ',' order by u.nome, ra.data_aula), '') from public.presencas p join public.usuarios u on u.id = p.usuario_id join public.registros_aula ra on ra.id = p.registro_aula_id$q$ $f$;
create function pg_temp.sql_registros() returns text language sql as $f$
  select $q$select coalesce(string_agg(distinct t.nome, ',' order by t.nome), '') from public.registros_aula ra join public.turmas t on t.id = ra.turma_id$q$ $f$;
create function pg_temp.sql_tentativas() returns text language sql as $f$
  select $q$select coalesce(string_agg(u.nome || '|' || at.nota || '/' || at.nota_maxima, ',' order by u.nome), '') from public.avaliacao_tentativas at join public.usuarios u on u.id = at.usuario_id$q$ $f$;
create function pg_temp.sql_frequencia() returns text language sql as $f$
  select $q$select coalesce(string_agg(u.nome || '|' || t.nome || '|' || f.total_presencas || '/' || f.total_aulas || '|' || f.percentual_frequencia, ',' order by u.nome, t.nome), '') from public.frequencia_consolidada f join public.usuarios u on u.id = f.usuario_id join public.turmas t on t.id = f.turma_id$q$ $f$;

-- Attendance and attempts (fixture, owner level): A1 presente on 7A (twice) + ausente,
-- A2 presente on 7A, A3 presente on 7B.
insert into public.registros_aula(id, tenant_id, turma_id, disciplina_id, professor_id, data_aula, ambiente) values
 ('ea000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-00000000000a','e6000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000002','2027-03-01','SC008 QA'),
 ('ea000000-0000-0000-0000-000000000002','e1000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-00000000000a','e6000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000002','2027-03-02','SC008 QA'),
 ('ea000000-0000-0000-0000-000000000003','e1000000-0000-0000-0000-000000000001','e7000000-0000-0000-0000-00000000000b','e6000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000002','2027-03-03','SC008 QA');
insert into public.presencas(tenant_id, registro_aula_id, usuario_id, situacao) values
 ('e1000000-0000-0000-0000-000000000001','ea000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000003','presente'),
 ('e1000000-0000-0000-0000-000000000001','ea000000-0000-0000-0000-000000000002','e4000000-0000-0000-0000-000000000003','ausente'),
 ('e1000000-0000-0000-0000-000000000001','ea000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000005','presente'),
 ('e1000000-0000-0000-0000-000000000001','ea000000-0000-0000-0000-000000000003','e4000000-0000-0000-0000-000000000006','presente');
insert into public.avaliacao_tentativas(id, tenant_id, avaliacao_id, matricula_id, usuario_id, numero_tentativa, situacao, nota, nota_maxima, percentual, aprovada) values
 ('eb000000-0000-0000-0000-000000000001','e1000000-0000-0000-0000-000000000001','e9000000-0000-0000-0000-000000000001','e8000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000003',1,'enviada',8.5,10,85,true);

-- ---------------------------------------------------------------------------
-- Criterion 1: gestão creates a responsável (profile, session school) + invite.
-- ---------------------------------------------------------------------------
select pg_temp.check('C1-SETUP-SC004-ATRIBUI-PROF-A-7A','1','gestor A',:GA,
  format('select public.create_teacher_assignment(%L::uuid, %L::uuid, %L::uuid)::text',
    'e4000000-0000-0000-0000-000000000002','e7000000-0000-0000-0000-00000000000a','e6000000-0000-0000-0000-000000000001'),'OK');
\o /dev/null
select set_config('sc008.novo', pg_temp.check('C1-GESTOR-A-CRIA-RESPONSAVEL-NOVO','1','gestor A',:GA,
  pg_temp.sql_criar_responsavel('  Maria   da Silva ','Maria.Silva@SC008QA.invalid','123.456.789-01','(11) 99999-0000',
    'e2000000-0000-0000-0000-000000000001'),'OK'), true) is not null as novo;
\o
select pg_temp.assert_state('C1-RESPONSAVEL-PERFIL-TENANT-E-SEM-LOGIN','1',
  (select u.perfil = 'responsavel' and u.ativo and u.auth_user_id is null
      and u.tenant_id = 'e1000000-0000-0000-0000-000000000001'
      and u.nome = 'Maria da Silva' and u.email = 'maria.silva@sc008qa.invalid' and u.cpf = '12345678901'
     from public.usuarios u where u.id = (current_setting('sc008.novo')::jsonb ->> 'responsavel_id')::uuid),
  'perfil responsavel, ativo, sem login, escola da sessão, nome/e-mail normalizados');
select pg_temp.assert_state('C1-CONVITE-64-HEX-E-SO-HASH-ARMAZENADO','1',
  (current_setting('sc008.novo')::jsonb ->> 'convite') ~ '^[0-9a-f]{64}$'
  and (select c.token_hash = encode(extensions.digest(current_setting('sc008.novo')::jsonb ->> 'convite', 'sha256'), 'hex')
              and c.consumed_at is null
              and c.expires_at between now() + interval '23 hours 59 minutes' and now() + interval '24 hours 1 minute'
              and c.tenant_id = 'e1000000-0000-0000-0000-000000000001'
         from public.usuario_vinculo_convites c
         where c.usuario_id = (current_setting('sc008.novo')::jsonb ->> 'responsavel_id')::uuid),
  'token returned once; only sha256 stored; 24 h expiry; pending');
select pg_temp.check('C1-EMAIL-INVALIDO','1','gestor A',:GA,pg_temp.sql_criar_responsavel('Sem Email','sem-arroba.invalid'),
  'DENY:22023',null,'email do responsavel invalido');
select pg_temp.check('C1-NOME-VAZIO','1','gestor A',:GA,pg_temp.sql_criar_responsavel('   ','x@sc008qa.invalid'),
  'DENY:22023',null,'nome do responsavel invalido');
select pg_temp.check('C1-CPF-INVALIDO','1','gestor A',:GA,pg_temp.sql_criar_responsavel('Cpf','cpf@sc008qa.invalid','123'),
  'DENY:22023',null,'cpf do responsavel invalido');
select pg_temp.check('C1-TELEFONE-INVALIDO','1','gestor A',:GA,pg_temp.sql_criar_responsavel('Tel','tel@sc008qa.invalid',null,'123'),
  'DENY:22023',null,'telefone do responsavel invalido');
select pg_temp.check('C1-EMAIL-DUPLICADO-NORMALIZADO','1','gestor A',:GA,
  pg_temp.sql_criar_responsavel('Outra Maria',' maria.silva@sc008qa.invalid '),
  'DENY:23505',null,'ja existe usuario com este email nesta escola');
select pg_temp.check('C1-UNIDADE-DE-OUTRA-ESCOLA','1','gestor A',:GA,
  pg_temp.sql_criar_responsavel('Unidade B','unid-b@sc008qa.invalid',null,null,'f2000000-0000-0000-0000-000000000001'),
  'DENY:42501',null,'unidade fora do tenant');
select pg_temp.check('C1-PROFESSOR-NAO-CRIA-RESPONSAVEL','1','prof A',:PA,
  pg_temp.sql_criar_responsavel('Prof','prof-resp@sc008qa.invalid'),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.assert_state('C1-NENHUM-CADASTRO-INVALIDO-PERSISTIU','1',
  (select count(*) from public.usuarios where tenant_id = 'e1000000-0000-0000-0000-000000000001' and perfil = 'responsavel') = 4,
  'School A: RP1, RP2, inativo + 1 novo (fixtures)');

-- ---------------------------------------------------------------------------
-- Criterion 2: explicit links responsável ↔ aluno ↔ escola; closed parentesco list.
-- ---------------------------------------------------------------------------
\o /dev/null
select set_config('sc008.v1', pg_temp.check('C2-GESTOR-A-VINCULA-RP1-A1','2','gestor A',:GA,
  pg_temp.sql_vinculo('e4000000-0000-0000-0000-000000000007','e4000000-0000-0000-0000-000000000003','  Mae ', true, true),'OK'), true) is not null as v1;
\o
select pg_temp.assert_state('C2-VINCULO-EXPLICITO-ESCOLA-AUTORIA','2',
  (select v.tenant_id = 'e1000000-0000-0000-0000-000000000001' and v.parentesco = 'mae' and v.principal
      and v.autorizado_retirar and v.ativo and v.criado_por = 'e4000000-0000-0000-0000-000000000001'
      and v.revogado_em is null and v.revogado_por is null
     from public.vinculos_responsavel_aluno v where v.id = current_setting('sc008.v1')::uuid),
  'tenant from session; parentesco normalizado; criado_por = gestor; ativo');
select pg_temp.check('C2-PARENTESCO-FORA-DA-LISTA','2','gestor A',:GA,
  pg_temp.sql_vinculo('e4000000-0000-0000-0000-000000000007','e4000000-0000-0000-0000-000000000005','babá'),
  'DENY:22023',null,'parentesco invalido');
select pg_temp.check('C2-PARENTESCO-FORA-DA-LISTA-INSERT-DIRETO','2','gestor A',:GA,
  format('insert into public.vinculos_responsavel_aluno(tenant_id, responsavel_id, aluno_id, parentesco) values (%L, %L, %L, %L) returning id::text',
    'e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000007','e4000000-0000-0000-0000-000000000005','Baba'),
  'DENY:23514',null,'new row for relation "vinculos_responsavel_aluno" violates check constraint "vinculos_responsavel_parentesco_ck_sc008"');
select pg_temp.check('C2-DUPLICADO-ATIVO','2','gestor A',:GA,
  pg_temp.sql_vinculo('e4000000-0000-0000-0000-000000000007','e4000000-0000-0000-0000-000000000003','pai'),
  'DENY:23505',null,'ja existe vinculo ativo entre este responsavel e este aluno');
select pg_temp.check('C2-AUTO-VINCULO','2','gestor A',:GA,
  pg_temp.sql_vinculo('e4000000-0000-0000-0000-000000000003','e4000000-0000-0000-0000-000000000003','outro'),
  'DENY:22023',null,'responsavel e aluno invalidos');
select pg_temp.check('C2-PROFESSOR-COMO-RESPONSAVEL','2','gestor A',:GA,
  pg_temp.sql_vinculo('e4000000-0000-0000-0000-000000000002','e4000000-0000-0000-0000-000000000003','pai'),
  'DENY:23514',null,'usuario nao e um responsavel ativo');
select pg_temp.check('C2-ALUNO-COMO-RESPONSAVEL','2','gestor A',:GA,
  pg_temp.sql_vinculo('e4000000-0000-0000-0000-000000000005','e4000000-0000-0000-0000-000000000003','irmao'),
  'DENY:23514',null,'usuario nao e um responsavel ativo');
select pg_temp.check('C2-RESPONSAVEL-COMO-ALUNO','2','gestor A',:GA,
  pg_temp.sql_vinculo('e4000000-0000-0000-0000-000000000008','e4000000-0000-0000-0000-000000000007','outro'),
  'DENY:23514',null,'usuario nao e um aluno ativo');
select pg_temp.check('C2-RESPONSAVEL-INATIVO','2','gestor A',:GA,
  pg_temp.sql_vinculo('e4000000-0000-0000-0000-000000000009','e4000000-0000-0000-0000-000000000003','pai'),
  'DENY:23514',null,'usuario nao e um responsavel ativo');
select pg_temp.check('C2-INSERT-DIRETO-JA-REVOGADO','2','gestor A',:GA,
  format('insert into public.vinculos_responsavel_aluno(tenant_id, responsavel_id, aluno_id, parentesco, ativo) values (%L, %L, %L, %L, false) returning id::text',
    'e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000007','e4000000-0000-0000-0000-000000000005','pai'),
  'DENY:23514',null,'vinculo deve ser criado ativo e sem dados de revogacao');
select pg_temp.assert_state('C2-SO-UM-VINCULO-ATIVO-RP1-A1','2',
  (select count(*) from public.vinculos_responsavel_aluno where responsavel_id = 'e4000000-0000-0000-0000-000000000007') = 1,
  'negatives created nothing');
-- One responsável, several students (RP1: A1 + A2).
\o /dev/null
select set_config('sc008.v2', pg_temp.check('C2-RP1-VINCULADO-A-SEGUNDO-ALUNO','2','gestor A',:GA,
  pg_temp.sql_vinculo('e4000000-0000-0000-0000-000000000007','e4000000-0000-0000-0000-000000000005','mae'),'OK'), true) is not null as v2;
\o
select pg_temp.check('C2-GESTOR-A-LISTA-VINCULOS','2','gestor A',:GA,pg_temp.sql_list_vinculos(),'OK',
  'SC008 Aluno A1|mae|true|true|true,SC008 Aluno A2|mae|false|false|true');

-- ---------------------------------------------------------------------------
-- Criterion 3: another school cannot read, link, revoke or mass-update.
-- ---------------------------------------------------------------------------
\o /dev/null
select pg_temp.check('C3-GESTOR-B-CRIA-O-PROPRIO-RESPONSAVEL','3','gestor B',:GB,
  pg_temp.sql_criar_responsavel('Resp B 2','resp-b2@sc008qa.invalid'),'OK');
\o
select pg_temp.check('C3-GESTOR-B-VE-SO-SEU-RESPONSAVEL','3','gestor B',:GB,
  $q$select coalesce(string_agg(email, ',' order by email), '') from public.usuarios where perfil = 'responsavel'$q$,
  'OK','resp-b2@sc008qa.invalid,sc008-rpb@sc008qa.invalid');
select pg_temp.check('C3-GESTOR-B-NAO-VE-VINCULOS-DA-A','3','gestor B',:GB,pg_temp.sql_list_vinculos(),'OK','');
select pg_temp.check('C3-GESTOR-B-NAO-VINCULA-RESPONSAVEL-DA-A','3','gestor B',:GB,
  pg_temp.sql_vinculo('e4000000-0000-0000-0000-000000000007','f4000000-0000-0000-0000-000000000003','mae'),
  'DENY:23514',null,'responsavel nao encontrado nesta escola');
select pg_temp.check('C3-GESTOR-B-NAO-VINCULA-ALUNO-DA-A','3','gestor B',:GB,
  pg_temp.sql_vinculo('f4000000-0000-0000-0000-000000000002','e4000000-0000-0000-0000-000000000003','mae'),
  'DENY:23514',null,'aluno nao encontrado nesta escola');
select pg_temp.check('C3-GESTOR-B-NAO-REVOGA-VINCULO-DA-A','3','gestor B',:GB,
  pg_temp.sql_revogar(current_setting('sc008.v1'),'intruso'),'DENY:23514',null,'vinculo nao encontrado nesta escola');
select pg_temp.check('C3-GESTOR-B-UPDATE-DIRETO-VINCULO-DA-A-SEM-EFEITO','3','gestor B',:GB,
  format('with x as (update public.vinculos_responsavel_aluno set parentesco = %L where id = %L returning 1) select count(*)::text from x',
    'tio', current_setting('sc008.v1')),'OK','0');
do $massa$
declare v_rows bigint := -1; v_state text := '';
begin
  begin
    perform set_config('request.jwt.claim.sub', 'f3000000-0000-0000-0000-000000000001', true);
    perform set_config('request.jwt.claims', json_build_object('sub','f3000000-0000-0000-0000-000000000001','role','authenticated')::text, true);
    set local role authenticated;
    update public.vinculos_responsavel_aluno set parentesco = 'tio';
    get diagnostics v_rows = row_count;
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate;
  end;
  reset role;
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', '', true);
  perform pg_temp.assert_state('C3-GESTOR-B-UPDATE-EM-MASSA-NAO-ALCANCA-A','3',
    v_state = '' and v_rows = 0 and not exists (select 1 from public.vinculos_responsavel_aluno where parentesco = 'tio'),
    format('unfiltered UPDATE by gestor B: rows=%s sqlstate=%s', v_rows, v_state));
end $massa$;
select pg_temp.check('C3-INSERT-DIRETO-COM-TENANT-DA-A','3','gestor B',:GB,
  format('insert into public.vinculos_responsavel_aluno(tenant_id, responsavel_id, aluno_id, parentesco) values (%L, %L, %L, %L) returning id::text',
    'e1000000-0000-0000-0000-000000000001','f4000000-0000-0000-0000-000000000002','f4000000-0000-0000-0000-000000000003','mae'),
  'DENY:42501',null,'escrita fora da escola da sessao');
select pg_temp.check('C3-INSERT-DIRETO-TENANT-B-COM-RESPONSAVEL-DA-A','3','gestor B',:GB,
  format('insert into public.vinculos_responsavel_aluno(tenant_id, responsavel_id, aluno_id, parentesco) values (%L, %L, %L, %L) returning id::text',
    'f1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000007','f4000000-0000-0000-0000-000000000003','mae'),
  'DENY:23514',null,'responsavel nao encontrado nesta escola');
select pg_temp.assert_state('C3-FK-COMPOSTA-BARRA-ESCRITA-PRIVILEGIADA','3',
  (select bool_and(convalidated) from pg_constraint
    where conname in ('vinculos_responsavel_tenant_fk_sc008','vinculos_aluno_tenant_fk_sc008')),
  'tenant-aware composite FKs installed and validated');
do $cross$
declare v_state text;
begin
  begin
    -- Owner disables the SC-008 guard trigger: only the composite FK may stop it.
    alter table public.vinculos_responsavel_aluno disable trigger trg_sc008_guard_vinculo_responsavel;
    insert into public.vinculos_responsavel_aluno(tenant_id, responsavel_id, aluno_id, parentesco)
    values ('f1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000007','f4000000-0000-0000-0000-000000000003','mae');
    v_state := 'INSERTED';
    raise exception '__SC008_UNDO__';
  exception when others then
    if v_state is null then get stacked diagnostics v_state = returned_sqlstate; end if;
  end;
  perform pg_temp.assert_state('C3-OWNER-SEM-TRIGGER-AINDA-BARRADO-PELA-FK','3', v_state = '23503',
    'owner insert of a School A responsável into School B with the guard disabled: ' || v_state);
  perform pg_temp.assert_state('C3-TRIGGER-REATIVADO-APOS-PROVA','3',
    (select tgenabled = 'O' from pg_trigger where tgname = 'trg_sc008_guard_vinculo_responsavel'), 'guard trigger enabled again');
end $cross$;
-- RP1 (school A) cannot reach school B's student through any portal.
select pg_temp.check('C3-RP1-NAO-VE-ALUNO-DA-B','3','resp RP1',:RP1,
  $q$select count(*)::text from public.usuarios where id = 'f4000000-0000-0000-0000-000000000003'$q$,'OK','0');
select pg_temp.check('C3-RB-NAO-VE-ALUNOS-DA-A','3','resp B',:RB,pg_temp.sql_meus_alunos(),'OK','');

-- ---------------------------------------------------------------------------
-- Criterion 4: professor sees no responsáveis and no links; student creates nothing.
-- ---------------------------------------------------------------------------
select pg_temp.check('C4-PROF-A-NAO-VE-VINCULOS','4','prof A',:PA,pg_temp.sql_list_vinculos(),'OK','');
select pg_temp.check('C4-PROF-A-NAO-VE-RESPONSAVEL-DA-A1','4','prof A',:PA,
  $q$select count(*)::text from public.usuarios where id = 'e4000000-0000-0000-0000-000000000007'$q$,'OK','0');
select pg_temp.check('C4-PROF-A-SO-VE-OS-ALUNOS-DA-ATRIBUICAO-PARA-CHAMADA','4','prof A',:PA,
  $q$select coalesce(string_agg(nome, ',' order by nome), '') from public.usuarios where perfil = 'aluno'$q$,'OK','');
select pg_temp.check('C4-PROF-A-NAO-VINCULA','4','prof A',:PA,
  pg_temp.sql_vinculo('e4000000-0000-0000-0000-000000000007','e4000000-0000-0000-0000-000000000003','pai'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C4-PROF-A-NAO-REVOGA','4','prof A',:PA,
  pg_temp.sql_revogar(current_setting('sc008.v1'),'prof'),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C4-AL1-NAO-CRIA-RESPONSAVEL','4','aluno A1',:AL1,
  pg_temp.sql_criar_responsavel('Aluno','aluno-resp@sc008qa.invalid'),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C4-AL1-VE-SO-O-PROPRIO-VINCULO','4','aluno A1',:AL1,
  $q$select coalesce(string_agg(responsavel_id::text, ','), '') from public.vinculos_responsavel_aluno$q$,
  'OK','e4000000-0000-0000-0000-000000000007');

-- ---------------------------------------------------------------------------
-- Criterion 5: students, anon and responsáveis do not write.
-- ---------------------------------------------------------------------------
select pg_temp.check('C5-AL1-INSERT-DIRETO-VINCULO','5','aluno A1',:AL1,
  format('insert into public.vinculos_responsavel_aluno(tenant_id, responsavel_id, aluno_id, parentesco) values (%L, %L, %L, %L) returning id::text',
    'e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000008','e4000000-0000-0000-0000-000000000003','tio'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C5-RP1-INSERT-DIRETO-VINCULO','5','resp RP1',:RP1,
  format('insert into public.vinculos_responsavel_aluno(tenant_id, responsavel_id, aluno_id, parentesco) values (%L, %L, %L, %L) returning id::text',
    'e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000008','e4000000-0000-0000-0000-000000000003','tio'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C5-RP1-UPDATE-DIRETO-SEM-EFEITO','5','resp RP1',:RP1,
  format('with x as (update public.vinculos_responsavel_aluno set parentesco = %L where id = %L returning 1) select count(*)::text from x',
    'tia', current_setting('sc008.v1')),'OK','0');
select pg_temp.check('C5-RP1-NAO-CRIA-VINCULO','5','resp RP1',:RP1,
  pg_temp.sql_vinculo('e4000000-0000-0000-0000-000000000007','e4000000-0000-0000-0000-000000000006','mae'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C5-RP1-NAO-REVOGA-O-PROPRIO-VINCULO','5','resp RP1',:RP1,
  pg_temp.sql_revogar(current_setting('sc008.v1'),'quero sair'),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C5-RP1-NAO-APAGA','5','resp RP1',:RP1,
  'delete from public.vinculos_responsavel_aluno returning id::text','DENY:42501',null,'permission denied for table vinculos_responsavel_aluno');
select pg_temp.check('C5-AL1-NAO-VE-VINCULOS-DE-A2','5','aluno A1',:AL1,
  format('select count(*)::text from public.vinculos_responsavel_aluno where aluno_id = %L','e4000000-0000-0000-0000-000000000005'),'OK','0');
select pg_temp.check('C5-ANON-NAO-CRIA-RESPONSAVEL','5','anon',:ANON,
  pg_temp.sql_criar_responsavel('Anon','anon@sc008qa.invalid'),'DENY:42501',null,'permission denied for function criar_responsavel');
select pg_temp.check('C5-ANON-NAO-CRIA-VINCULO','5','anon',:ANON,
  pg_temp.sql_vinculo('e4000000-0000-0000-0000-000000000007','e4000000-0000-0000-0000-000000000003','pai'),
  'DENY:42501',null,'permission denied for function criar_vinculo_responsavel');
select pg_temp.check('C5-ANON-NAO-REVOGA','5','anon',:ANON,
  pg_temp.sql_revogar(current_setting('sc008.v1'),'anon'),'DENY:42501',null,'permission denied for function revogar_vinculo_responsavel');
select pg_temp.check('C5-ANON-NAO-LE-VINCULOS','5','anon',:ANON,
  'select count(*)::text from public.vinculos_responsavel_aluno','DENY:42501',null,'permission denied for table vinculos_responsavel_aluno');
select pg_temp.check('C5-ANON-NAO-CHAMA-HELPER','5','anon',:ANON,
  format('select public.responsavel_vinculado(%L::uuid)::text','e4000000-0000-0000-0000-000000000003'),
  'DENY:42501',null,'permission denied for function responsavel_vinculado');
-- anon keeps the platform's default table grant on usuarios (pre-existing, not from 054);
-- RLS with no anon policy is what closes it: zero rows, never a row.
select pg_temp.check('C5-ANON-NAO-VE-USUARIOS','5','anon',:ANON,
  'select count(*)::text from public.usuarios','OK','0');
select pg_temp.check('C5-ANON-NAO-VE-MATRICULAS','5','anon',:ANON,
  'select count(*)::text from public.matriculas','OK','0');
select pg_temp.check('C5-ANON-NAO-CHAMA-HELPER-NA-TURMA','5','anon',:ANON,
  format('select public.responsavel_na_turma(%L::uuid)::text','e7000000-0000-0000-0000-00000000000a'),
  'DENY:42501',null,'permission denied for function responsavel_na_turma');
select pg_temp.check('C5-GESTOR-A-NAO-APAGA-VINCULO','5','gestor A',:GA,
  'delete from public.vinculos_responsavel_aluno returning id::text','DENY:42501',null,'permission denied for table vinculos_responsavel_aluno');
select pg_temp.check('C5-GESTOR-A-NAO-REESCREVE-AUTORIA','5','gestor A',:GA,
  format('update public.vinculos_responsavel_aluno set criado_por = null where id = %L returning id::text', current_setting('sc008.v1')),
  'DENY:42501',null,'permission denied for table vinculos_responsavel_aluno');
select pg_temp.check('C5-GESTOR-A-NAO-TROCA-ALUNO','5','gestor A',:GA,
  format('update public.vinculos_responsavel_aluno set aluno_id = %L where id = %L returning id::text',
    'e4000000-0000-0000-0000-000000000006', current_setting('sc008.v1')),
  'DENY:42501',null,'permission denied for table vinculos_responsavel_aluno');
select pg_temp.check('C5-GESTOR-A-NAO-REATIVA-SEM-REVOGACAO','5','gestor A',:GA,
  format('update public.vinculos_responsavel_aluno set revogado_motivo = %L where id = %L returning id::text',
    'sem revogar', current_setting('sc008.v1')),
  'DENY:23514',null,'vinculo ativo nao aceita dados de revogacao');

-- ---------------------------------------------------------------------------
-- Criterion 6: the responsável portal only reaches authorized students.
-- ---------------------------------------------------------------------------
select pg_temp.check('C6-RP1-VE-OS-DOIS-ALUNOS-VINCULADOS','6','resp RP1',:RP1,pg_temp.sql_meus_alunos(),'OK',
  'SC008 Aluno A1,SC008 Aluno A2');
select pg_temp.check('C6-RP1-VE-MATRICULAS-DOS-VINCULADOS','6','resp RP1',:RP1,pg_temp.sql_matriculas(),'OK',
  'SC008 Aluno A1|SC008 7A|ativa,SC008 Aluno A2|SC008 7A|ativa');
select pg_temp.check('C6-RP1-VE-PRESENCAS-DOS-VINCULADOS','6','resp RP1',:RP1,pg_temp.sql_presencas(),'OK',
  'SC008 Aluno A1|presente|2027-03-01,SC008 Aluno A1|ausente|2027-03-02,SC008 Aluno A2|presente|2027-03-01');
select pg_temp.check('C6-RP1-VE-REGISTROS-SO-DAS-TURMAS-DOS-VINCULADOS','6','resp RP1',:RP1,pg_temp.sql_registros(),'OK','SC008 7A');
select pg_temp.check('C6-RP1-VE-TENTATIVAS-DO-VINCULADO','6','resp RP1',:RP1,pg_temp.sql_tentativas(),'OK','SC008 Aluno A1|8.50/10.00');
select pg_temp.check('C6-RP1-VE-FREQUENCIA-DO-VINCULADO','6','resp RP1',:RP1,pg_temp.sql_frequencia(),'OK',
  'SC008 Aluno A1|SC008 7A|1/2|50.0,SC008 Aluno A2|SC008 7A|1/1|100.0');
select pg_temp.check('C6-RP1-NAO-VE-ALUNO-NAO-VINCULADO','6','resp RP1',:RP1,
  format('select count(*)::text from public.matriculas where usuario_id = %L','e4000000-0000-0000-0000-000000000006'),'OK','0');
select pg_temp.check('C6-RP2-VE-SO-O-PROPRIO-VINCULO','6','resp RP2',:RP2,
  'select count(*)::text from public.vinculos_responsavel_aluno','OK','0');
select pg_temp.check('C6-RP2-NAO-VE-DADOS-DE-A1','6','resp RP2',:RP2,pg_temp.sql_matriculas(),'OK','');
select pg_temp.check('C6-RP2-NAO-VE-PRESENCAS-DE-A1','6','resp RP2',:RP2,pg_temp.sql_frequencia(),'OK','');
select pg_temp.check('C6-RP2-NAO-VE-DADOS-DO-ALUNO','6','resp RP2',:RP2,
  format('select count(*)::text from public.usuarios where id = %L','e4000000-0000-0000-0000-000000000003'),'OK','0');
select pg_temp.check('C6-ALUNO-A1-CONTINUA-VENDO-A-PROPRIA-MATRICULA','6','aluno A1',:AL1,pg_temp.sql_matriculas(),'OK','SC008 Aluno A1|SC008 7A|ativa');
select pg_temp.check('C6-GESTOR-A-CONTINUA-VENDO-TUDO','6','gestor A',:GA,
  $q$select count(*)::text from public.matriculas where tenant_id = 'e1000000-0000-0000-0000-000000000001'$q$,'OK','3');

-- ---------------------------------------------------------------------------
-- Criterion 7: revocation keeps history, freezes the link and cuts access.
-- ---------------------------------------------------------------------------
select pg_temp.check('C7-CORRIGE-VINCULO-ATIVO','7','gestor A',:GA,
  pg_temp.sql_atualizar(current_setting('sc008.v2'),'TIO',true,false),'OK','true');
select pg_temp.check('C7-CORRECAO-PARENTESCO-INVALIDO','7','gestor A',:GA,
  pg_temp.sql_atualizar(current_setting('sc008.v2'),'vizinho',true,false),'DENY:22023',null,'parentesco invalido');
select pg_temp.check('C7-REVOGACAO-SEM-MOTIVO','7','gestor A',:GA,
  pg_temp.sql_revogar(current_setting('sc008.v2'),'  x '),'DENY:22023',null,'motivo da revogacao invalido');
select pg_temp.check('C7-REVOGACAO-COM-MOTIVO-LONGO-DEMAIS','7','gestor A',:GA,
  pg_temp.sql_revogar(current_setting('sc008.v2'),repeat('a', 501)),'DENY:22023',null,'motivo da revogacao invalido');
select pg_temp.check('C7-GESTOR-A-REVOGA-V2','7','gestor A',:GA,
  pg_temp.sql_revogar(current_setting('sc008.v2'),'  Mudança   de escola  '),'OK','true');
select pg_temp.assert_state('C7-REVOGACAO-RECORDA-QUEM-QUANDO-E-POR-QUE','7',
  (select v.ativo is false and v.revogado_por = 'e4000000-0000-0000-0000-000000000001'
      and v.revogado_em >= v.created_at and v.revogado_motivo = 'Mudança de escola'
      and v.updated_at >= v.revogado_em
     from public.vinculos_responsavel_aluno v where v.id = current_setting('sc008.v2')::uuid),
  'ativo=false; revogado_por from session; revogado_em; normalized motivo; row kept');
select pg_temp.check('C7-RP1-PERDE-ACESSO-A-A2-NA-HORA','7','resp RP1',:RP1,pg_temp.sql_meus_alunos(),'OK','SC008 Aluno A1');
select pg_temp.check('C7-RP1-NAO-VE-MATRICULA-DE-A2','7','resp RP1',:RP1,pg_temp.sql_matriculas(),'OK','SC008 Aluno A1|SC008 7A|ativa');
select pg_temp.check('C7-RP1-NAO-VE-PRESENCA-DE-A2','7','resp RP1',:RP1,pg_temp.sql_frequencia(),'OK','SC008 Aluno A1|SC008 7A|1/2|50.0');
select pg_temp.check('C7-RP1-NAO-VE-VINCULO-REVOGADO','7','resp RP1',:RP1,
  'select count(*)::text from public.vinculos_responsavel_aluno','OK','1');
select pg_temp.check('C7-GESTOR-A-CONSULTA-HISTORICO-REVOGADO','7','gestor A',:GA,
  $q$select coalesce(string_agg(parentesco || ':' || ativo || ':' || coalesce(revogado_motivo, '-'), ',' order by created_at, id), '') from public.vinculos_responsavel_aluno where aluno_id = 'e4000000-0000-0000-0000-000000000005'$q$,
  'OK','tio:false:Mudança de escola');
select pg_temp.check('C7-REVOGACAO-REPETIDA','7','gestor A',:GA,
  pg_temp.sql_revogar(current_setting('sc008.v2'),'de novo'),'DENY:23514',null,'vinculo ja revogado');
select pg_temp.check('C7-CORRIGIR-REVOGADO','7','gestor A',:GA,
  pg_temp.sql_atualizar(current_setting('sc008.v2'),'mae',false,false),'DENY:23514',null,'vinculo ja revogado');
select pg_temp.check('C7-UPDATE-DIRETO-REVOGADO','7','gestor A',:GA,
  format('update public.vinculos_responsavel_aluno set parentesco = %L where id = %L returning id::text','mae', current_setting('sc008.v2')),
  'DENY:23514',null,'vinculo revogado e imutavel');
select pg_temp.check('C7-REATIVACAO-DIRETA-BLOQUEADA','7','gestor A',:GA,
  format('update public.vinculos_responsavel_aluno set ativo = true where id = %L returning id::text', current_setting('sc008.v2')),
  'DENY:23514',null,'vinculo revogado e imutavel');
select pg_temp.check('C7-RP1-NAO-ATUALIZA-VINCULO','7','resp RP1',:RP1,
  pg_temp.sql_atualizar(current_setting('sc008.v1'),'pai',true,true),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.assert_state('C7-HISTORICO-INTACTO-APOS-NEGATIVAS','7',
  (select v.ativo is false and v.revogado_motivo = 'Mudança de escola'
     from public.vinculos_responsavel_aluno v where v.id = current_setting('sc008.v2')::uuid),
  'revoked row unchanged by negatives');
-- Re-linking creates a NEW row; the revoked one stays as history.
\o /dev/null
select set_config('sc008.v3', pg_temp.check('C7-REVINCULO-CRIA-NOVA-LINHA','7','gestor A',:GA,
  pg_temp.sql_vinculo('e4000000-0000-0000-0000-000000000007','e4000000-0000-0000-0000-000000000005','mae'),'OK'), true) is not null as v3;
\o
select pg_temp.assert_state('C7-REVINCULO-E-HISTORICO-CONVIVEM','7',
  current_setting('sc008.v3') <> current_setting('sc008.v2')
  and (select count(*) from public.vinculos_responsavel_aluno where aluno_id = 'e4000000-0000-0000-0000-000000000005') = 2
  and (select count(*) from public.vinculos_responsavel_aluno where aluno_id = 'e4000000-0000-0000-0000-000000000005' and ativo) = 1,
  '2 rows (1 revoked + 1 active)');
select pg_temp.check('C7-RP1-RECUPERA-ACESSO-A-A2','7','resp RP1',:RP1,pg_temp.sql_meus_alunos(),'OK','SC008 Aluno A1,SC008 Aluno A2');
select pg_temp.check('C7-REVINCULO-NAO-DUPLICA-ATIVO','7','gestor A',:GA,
  pg_temp.sql_vinculo('e4000000-0000-0000-0000-000000000007','e4000000-0000-0000-0000-000000000005','pai'),
  'DENY:23505',null,'ja existe vinculo ativo entre este responsavel e este aluno');

-- ---------------------------------------------------------------------------
-- Criterion 8: legacy data intact.
-- ---------------------------------------------------------------------------
select pg_temp.assert_state('C8-DADOS-LEGADOS-INALTERADOS','8',
  current_setting('sc008.legacy_before') =
  (select md5(string_agg(to_jsonb(m)::text, '|' order by m.id)) from public.matriculas m
    where m.tenant_id in ('e1000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001'))
  || ':' ||
  (select md5(string_agg(to_jsonb(u)::text, '|' order by u.id)) from public.usuarios u
    where u.tenant_id in ('e1000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001')
      and u.id not in (select (current_setting('sc008.novo')::jsonb ->> 'responsavel_id')::uuid
                       union select id from public.usuarios where email = 'resp-b2@sc008qa.invalid')),
  'matriculas byte-identical; usuarios unchanged except the two responsáveis created by the RPCs');


-- ---------------------------------------------------------------------------
-- Criterion 9 (reaudit P1): continuous authorization. The SAME ids change profile or
-- status after the link was created; reads must follow the CURRENT state, through the
-- direct table queries the portal makes (not only the screens).
-- ---------------------------------------------------------------------------
select pg_temp.check('C9-P1-RP1-VE-A1-E-A2-ANTES','9','resp RP1',:RP1,pg_temp.sql_meus_alunos(),'OK','SC008 Aluno A1,SC008 Aluno A2');
update public.usuarios set perfil = 'professor' where id = 'e4000000-0000-0000-0000-000000000007';
select pg_temp.check('C9-P1-RESPONSAVEL-CONVERTIDO-PROFESSOR-NAO-VE-ALUNOS','9','RP1 agora professor',:RP1,pg_temp.sql_meus_alunos(),'OK','');
select pg_temp.check('C9-P1-CONVERTIDO-NAO-VE-MATRICULAS','9','RP1 agora professor',:RP1,pg_temp.sql_matriculas(),'OK','');
select pg_temp.check('C9-P1-CONVERTIDO-NAO-VE-PRESENCAS','9','RP1 agora professor',:RP1,pg_temp.sql_presencas(),'OK','');
select pg_temp.check('C9-P1-CONVERTIDO-NAO-VE-FREQUENCIA','9','RP1 agora professor',:RP1,pg_temp.sql_frequencia(),'OK','');
select pg_temp.check('C9-P1-CONVERTIDO-NAO-VE-TENTATIVAS','9','RP1 agora professor',:RP1,pg_temp.sql_tentativas(),'OK','');
select pg_temp.check('C9-P1-CONVERTIDO-NAO-VE-REGISTROS','9','RP1 agora professor',:RP1,pg_temp.sql_registros(),'OK','');
select pg_temp.check('C9-P1-CONVERTIDO-NAO-VE-DADOS-DO-ALUNO','9','RP1 agora professor',:RP1,
  format('select count(*)::text from public.usuarios where id = %L','e4000000-0000-0000-0000-000000000003'),'OK','0');
select pg_temp.check('C9-P1-CONVERTIDO-NAO-VE-VINCULOS-ATIVOS','9','RP1 agora professor',:RP1,
  'select count(*)::text from public.vinculos_responsavel_aluno','OK','0');
select pg_temp.check('C9-P1-HELPER-VINCULADO-FALSE-PARA-CONVERTIDO','9','RP1 agora professor',:RP1,
  format('select public.responsavel_vinculado(%L::uuid)::text','e4000000-0000-0000-0000-000000000003'),'OK','false');
select pg_temp.check('C9-P1-HELPER-NA-TURMA-FALSE-PARA-CONVERTIDO','9','RP1 agora professor',:RP1,
  format('select public.responsavel_na_turma(%L::uuid)::text','e7000000-0000-0000-0000-00000000000a'),'OK','false');
select pg_temp.assert_state('C9-P1-VINCULO-NAO-FOI-TOCADO-PELA-TRANSICAO','9',
  (select count(*) from public.vinculos_responsavel_aluno where responsavel_id = 'e4000000-0000-0000-0000-000000000007' and ativo) = 2,
  'links stay active: access is revoked by the current profile, not by rewriting history');
update public.usuarios set perfil = 'responsavel' where id = 'e4000000-0000-0000-0000-000000000007';
select pg_temp.check('C9-P1-DE-VOLTA-A-RESPONSAVEL-RECUPERA-ACESSO','9','resp RP1',:RP1,pg_temp.sql_meus_alunos(),'OK','SC008 Aluno A1,SC008 Aluno A2');
-- Student deactivated: the portal no longer reaches that student, the other one stays.
update public.usuarios set ativo = false where id = 'e4000000-0000-0000-0000-000000000005';
select pg_temp.check('C9-P1-ALUNO-INATIVO-SAI-DO-PORTAL','9','resp RP1',:RP1,pg_temp.sql_meus_alunos(),'OK','SC008 Aluno A1');
select pg_temp.check('C9-P1-ALUNO-INATIVO-SEM-MATRICULA-VISIVEL','9','resp RP1',:RP1,pg_temp.sql_matriculas(),'OK','SC008 Aluno A1|SC008 7A|ativa');
select pg_temp.check('C9-P1-ALUNO-INATIVO-SEM-PRESENCA-VISIVEL','9','resp RP1',:RP1,pg_temp.sql_presencas(),'OK','SC008 Aluno A1|presente|2027-03-01,SC008 Aluno A1|ausente|2027-03-02');
select pg_temp.check('C9-P1-ALUNO-INATIVO-SEM-FREQUENCIA-VISIVEL','9','resp RP1',:RP1,pg_temp.sql_frequencia(),'OK','SC008 Aluno A1|SC008 7A|1/2|50.0');
select pg_temp.check('C9-P1-ALUNO-INATIVO-SEM-DADOS-DO-CADASTRO','9','resp RP1',:RP1,
  format('select count(*)::text from public.usuarios where id = %L','e4000000-0000-0000-0000-000000000005'),'OK','0');
select pg_temp.check('C9-P1-HELPER-FALSE-PARA-ALUNO-INATIVO','9','resp RP1',:RP1,
  format('select public.responsavel_vinculado(%L::uuid)::text','e4000000-0000-0000-0000-000000000005'),'OK','false');
select pg_temp.check('C9-P1-HELPER-TRUE-PARA-ALUNO-ATIVO','9','resp RP1',:RP1,
  format('select public.responsavel_vinculado(%L::uuid)::text','e4000000-0000-0000-0000-000000000003'),'OK','true');
select pg_temp.check('C9-P1-REGISTROS-COM-UM-VINCULADO-ATIVO','9','resp RP1',:RP1,pg_temp.sql_registros(),'OK','SC008 7A');
update public.usuarios set ativo = false where id = 'e4000000-0000-0000-0000-000000000003';
select pg_temp.check('C9-P1-SEM-VINCULADO-ATIVO-NAO-VE-REGISTROS-DA-TURMA','9','resp RP1',:RP1,pg_temp.sql_registros(),'OK','');
select pg_temp.check('C9-P1-SEM-VINCULADO-ATIVO-NA-TURMA-FALSE','9','resp RP1',:RP1,
  format('select public.responsavel_na_turma(%L::uuid)::text','e7000000-0000-0000-0000-00000000000a'),'OK','false');
update public.usuarios set ativo = true where id in ('e4000000-0000-0000-0000-000000000003','e4000000-0000-0000-0000-000000000005');
select pg_temp.check('C9-P1-ALUNO-REATIVADO-VOLTA-AO-PORTAL','9','resp RP1',:RP1,pg_temp.sql_meus_alunos(),'OK','SC008 Aluno A1,SC008 Aluno A2');
select pg_temp.check('C9-P1-REGISTROS-VOLTAM-COM-ALUNOS-ATIVOS','9','resp RP1',:RP1,pg_temp.sql_registros(),'OK','SC008 7A');
-- Responsável deactivated: nothing at all.
update public.usuarios set ativo = false where id = 'e4000000-0000-0000-0000-000000000007';
select pg_temp.check('C9-P1-RESPONSAVEL-INATIVO-NAO-VE-ALUNOS','9','RP1 inativo',:RP1,pg_temp.sql_meus_alunos(),'OK','');
select pg_temp.check('C9-P1-RESPONSAVEL-INATIVO-NAO-VE-VINCULOS','9','RP1 inativo',:RP1,
  'select count(*)::text from public.vinculos_responsavel_aluno','OK','0');
update public.usuarios set ativo = true where id = 'e4000000-0000-0000-0000-000000000007';
select pg_temp.check('C9-P1-RESPONSAVEL-REATIVADO-VOLTA-AO-PORTAL','9','resp RP1',:RP1,pg_temp.sql_meus_alunos(),'OK','SC008 Aluno A1,SC008 Aluno A2');
-- Student deactivated: the student's own view of who follows them also closes.
update public.usuarios set ativo = false where id = 'e4000000-0000-0000-0000-000000000003';
select pg_temp.check('C9-P1-ALUNO-INATIVO-NAO-VE-O-PROPRIO-VINCULO','9','aluno A1 inativo',:AL1,
  'select count(*)::text from public.vinculos_responsavel_aluno','OK','0');
update public.usuarios set ativo = true where id = 'e4000000-0000-0000-0000-000000000003';
select pg_temp.check('C9-P1-ALUNO-REATIVADO-VE-O-PROPRIO-VINCULO','9','aluno A1',:AL1,
  'select count(*)::text from public.vinculos_responsavel_aluno','OK','1');
select pg_temp.assert_state('C9-P1-TRANSICOES-RESTAURADAS','9',
  (select perfil = 'responsavel' and ativo from public.usuarios where id = 'e4000000-0000-0000-0000-000000000007')
  and (select bool_and(ativo) from public.usuarios where id in ('e4000000-0000-0000-0000-000000000003','e4000000-0000-0000-0000-000000000005')),
  'fixtures restored after the transitions');

-- ---------------------------------------------------------------------------
-- Criterion 10 (reaudit P2): order of checks in the privileged trigger. Temporary
-- permissive policies let non-staff sessions reach the trigger (RLS would normally stop
-- them earlier); the refusal must be UNIFORM and come BEFORE any lookup, so ids that
-- do not exist, belong to another profile, are inactive or belong to another school
-- produce the same message.
-- ---------------------------------------------------------------------------
create policy sc008_qa_tmp_insert on public.vinculos_responsavel_aluno
  for insert to authenticated with check (true);
create policy sc008_qa_tmp_update on public.vinculos_responsavel_aluno
  for update to authenticated using (true) with check (true);
create function pg_temp.sql_insert_raw(p_tenant text, p_resp text, p_aluno text) returns text language sql as $$
  select format('insert into public.vinculos_responsavel_aluno(tenant_id, responsavel_id, aluno_id, parentesco) values (%L, %L, %L, %L) returning id::text',
    p_tenant, p_resp, p_aluno, 'mae') $$;
select pg_temp.check('C10-PA-A-RESPONSAVEL-INEXISTENTE','10','prof A',:PA,pg_temp.sql_insert_raw('e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-0000000000ff','e4000000-0000-0000-0000-000000000006'),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C10-PA-B-RESPONSAVEL-PROFESSOR','10','prof A',:PA,pg_temp.sql_insert_raw('e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000002','e4000000-0000-0000-0000-000000000006'),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C10-PA-C-RESPONSAVEL-INATIVO','10','prof A',:PA,pg_temp.sql_insert_raw('e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000009','e4000000-0000-0000-0000-000000000006'),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C10-PA-D-RESPONSAVEL-DA-ESCOLA-B','10','prof A',:PA,pg_temp.sql_insert_raw('e1000000-0000-0000-0000-000000000001','f4000000-0000-0000-0000-000000000002','e4000000-0000-0000-0000-000000000006'),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C10-PA-E-TENANT-DA-ESCOLA-B','10','prof A',:PA,pg_temp.sql_insert_raw('f1000000-0000-0000-0000-000000000001','f4000000-0000-0000-0000-000000000002','f4000000-0000-0000-0000-000000000003'),'DENY:42501',null,'escrita fora da escola da sessao');
select pg_temp.check('C10-AL1-A-RESPONSAVEL-INEXISTENTE','10','aluno A1',:AL1,pg_temp.sql_insert_raw('e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-0000000000ff','e4000000-0000-0000-0000-000000000006'),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C10-AL1-B-RESPONSAVEL-PROFESSOR','10','aluno A1',:AL1,pg_temp.sql_insert_raw('e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000002','e4000000-0000-0000-0000-000000000006'),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C10-AL1-C-RESPONSAVEL-INATIVO','10','aluno A1',:AL1,pg_temp.sql_insert_raw('e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000009','e4000000-0000-0000-0000-000000000006'),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C10-AL1-D-RESPONSAVEL-DA-ESCOLA-B','10','aluno A1',:AL1,pg_temp.sql_insert_raw('e1000000-0000-0000-0000-000000000001','f4000000-0000-0000-0000-000000000002','e4000000-0000-0000-0000-000000000006'),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C10-AL1-E-TENANT-DA-ESCOLA-B','10','aluno A1',:AL1,pg_temp.sql_insert_raw('f1000000-0000-0000-0000-000000000001','f4000000-0000-0000-0000-000000000002','f4000000-0000-0000-0000-000000000003'),'DENY:42501',null,'escrita fora da escola da sessao');
select pg_temp.check('C10-RP1-A-RESPONSAVEL-INEXISTENTE','10','resp RP1',:RP1,pg_temp.sql_insert_raw('e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-0000000000ff','e4000000-0000-0000-0000-000000000006'),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C10-RP1-B-RESPONSAVEL-PROFESSOR','10','resp RP1',:RP1,pg_temp.sql_insert_raw('e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000002','e4000000-0000-0000-0000-000000000006'),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C10-RP1-C-RESPONSAVEL-INATIVO','10','resp RP1',:RP1,pg_temp.sql_insert_raw('e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000009','e4000000-0000-0000-0000-000000000006'),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C10-RP1-D-RESPONSAVEL-DA-ESCOLA-B','10','resp RP1',:RP1,pg_temp.sql_insert_raw('e1000000-0000-0000-0000-000000000001','f4000000-0000-0000-0000-000000000002','e4000000-0000-0000-0000-000000000006'),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C10-RP1-E-TENANT-DA-ESCOLA-B','10','resp RP1',:RP1,pg_temp.sql_insert_raw('f1000000-0000-0000-0000-000000000001','f4000000-0000-0000-0000-000000000002','f4000000-0000-0000-0000-000000000003'),'DENY:42501',null,'escrita fora da escola da sessao');
-- UPDATE of an existing link by a non-staff session (temporary permissive UPDATE policy):
-- either the row is invisible (zero rows) or the trigger refuses it uniformly. In both
-- cases nothing changes.
do $upd$
declare a record; r record; ok_total boolean := true;
begin
  for a in select * from (values ('e3000000-0000-0000-0000-000000000002'::uuid, 'prof A'), ('e3000000-0000-0000-0000-000000000003'::uuid, 'aluno A1'), ('e3000000-0000-0000-0000-000000000007'::uuid, 'resp RP1')) v(sub, rot) loop
    select * into r from pg_temp.act(a.sub, format('update public.vinculos_responsavel_aluno set parentesco = %L where id = %L returning id::text', 'tia', current_setting('sc008.v1')));
    perform pg_temp.assert_state('C10-' || replace(a.rot, ' ', '-') || '-UPDATE-DIRETO-SEM-EFEITO', '10',
      (not r.ok and r.msg = 'gestao ativa da escola requerida') or (r.ok and r.val is null),
      format('update by %s: ok=%s sqlstate=%s msg=%s', a.rot, r.ok, r.state, r.msg));
    ok_total := ok_total and ((not r.ok and r.msg = 'gestao ativa da escola requerida') or (r.ok and r.val is null));
  end loop;
  perform pg_temp.assert_state('C10-VINCULO-V1-INTACTO-APOS-UPDATES-NEGADOS', '10',
    (select parentesco = 'mae' and ativo from public.vinculos_responsavel_aluno where id = current_setting('sc008.v1')::uuid) and ok_total,
    'v1 unchanged');
end $upd$;
select pg_temp.check('C10-GESTOR-A-CONTRA-PROVA-INSERT-PERMITIDO','10','gestor A',:GA,
  pg_temp.sql_insert_raw('e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000008','e4000000-0000-0000-0000-000000000006'),'OK');
select pg_temp.check('C10-GESTOR-A-CONTRA-PROVA-UPDATE-PERMITIDO','10','gestor A',:GA,
  format('update public.vinculos_responsavel_aluno set parentesco = %L where id = %L returning id::text','mae', current_setting('sc008.v1')),'OK');
drop policy sc008_qa_tmp_insert on public.vinculos_responsavel_aluno;
drop policy sc008_qa_tmp_update on public.vinculos_responsavel_aluno;
select pg_temp.check('C10-SEM-POLITICA-TEMPORARIA-NO-FIM','10','aluno A1',:AL1,
  format('insert into public.vinculos_responsavel_aluno(tenant_id, responsavel_id, aluno_id, parentesco) values (%L, %L, %L, %L) returning id::text',
    'e1000000-0000-0000-0000-000000000001','e4000000-0000-0000-0000-000000000008','e4000000-0000-0000-0000-000000000003','tio'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.assert_state('C10-NENHUMA-TENTATIVA-PROFESSOR-CRIOU-VINCULO','10',
  not exists (select 1 from public.vinculos_responsavel_aluno where aluno_id = 'e4000000-0000-0000-0000-000000000006' and responsavel_id <> 'e4000000-0000-0000-0000-000000000008'),
  'only the gestor counter-proof row exists for A3');

-- ---------------------------------------------------------------------------
-- Criterion H: invite activation — hash, expiry, single use, signup e-mail, login.
-- ---------------------------------------------------------------------------
insert into auth.users(id, email, email_confirmed_at) values
 ('e3000000-0000-0000-0000-00000000000a','maria.silva@sc008qa.invalid',now()),
 ('e3000000-0000-0000-0000-00000000000b','outra.pessoa@sc008qa.invalid',now());
\o /dev/null
select set_config('sc008.token', current_setting('sc008.novo')::jsonb ->> 'convite', true) is not null as token;
\o
select pg_temp.check('H-CONVITE-CURTO-REJEITADO','H','maria',:MAR,
  'select public.vincular_minha_conta(left(current_setting(''sc008.token''), 63))::text','DENY:42501',null,'identidade ou convite invalido');
select pg_temp.check('H-CADASTRO-DE-OUTRO-EMAIL-REJEITADO','H','outra pessoa',:OUT,
  'select public.vincular_minha_conta(current_setting(''sc008.token''))::text','DENY:42501',null,'cadastro ausente ou ambiguo');
select pg_temp.check('H-ANON-NAO-ATIVA-CONVITE','H','anon',:ANON,
  'select public.vincular_minha_conta(current_setting(''sc008.token''))::text','DENY:42501',null,'permission denied for function vincular_minha_conta');
select pg_temp.check('H-MARIA-ATIVA-O-CONVITE-COM-LOGIN-PROPRIO','H','maria',:MAR,
  'select public.vincular_minha_conta(current_setting(''sc008.token''))::text','OK','true');
select pg_temp.assert_state('H-LOGIN-INDIVIDUAL-VINCULADO-AO-RESPONSAVEL','H',
  (select auth_user_id = 'e3000000-0000-0000-0000-00000000000a' and perfil = 'responsavel'
     from public.usuarios where id = (current_setting('sc008.novo')::jsonb ->> 'responsavel_id')::uuid)
  and (select consumed_at is not null from public.usuario_vinculo_convites
        where usuario_id = (current_setting('sc008.novo')::jsonb ->> 'responsavel_id')::uuid),
  'auth_user_id bound by the existing invite model; convite consumed');
select pg_temp.check('H-CONVITE-DE-USO-UNICO','H','maria',:MAR,
  'select public.vincular_minha_conta(current_setting(''sc008.token''))::text','DENY:42501',null,'identidade nao elegivel');
\o /dev/null
select set_config('sc008.maria', pg_temp.check('H-MARIA-ENTRA-COMO-GESTAO-VINCULA','H','gestor A',:GA,
  format('select public.criar_vinculo_responsavel(%L::uuid, %L::uuid, %L, false, true)::text',
    current_setting('sc008.novo')::jsonb ->> 'responsavel_id', 'e4000000-0000-0000-0000-000000000006', 'mae'),'OK'), true) is not null as maria_link;
\o
select pg_temp.check('H-MARIA-VE-SO-O-FILHO-VINCULADO','H','maria',:MAR,
  pg_temp.sql_meus_alunos(),'OK','SC008 Aluno A3');
select pg_temp.check('H-MARIA-NAO-VE-ALUNOS-DE-OUTROS-RESPONSAVEIS','H','maria',:MAR,
  pg_temp.sql_matriculas(),'OK','SC008 Aluno A3|SC008 7B|ativa');
-- Expired and reissued invites.
\o /dev/null
select set_config('sc008.exp', pg_temp.check('H-SETUP-RESPONSAVEL-PENDENTE','H','gestor A',:GA,
  pg_temp.sql_criar_responsavel('Pendente Expirado','pendente@sc008qa.invalid'),'OK'), true) is not null as pendente;
\o
insert into auth.users(id, email, email_confirmed_at) values
 ('e3000000-0000-0000-0000-00000000000c','pendente@sc008qa.invalid',now());
update public.usuario_vinculo_convites set expires_at = now() - interval '1 minute'
 where usuario_id = (current_setting('sc008.exp')::jsonb ->> 'responsavel_id')::uuid;
select pg_temp.check('H-CONVITE-EXPIRADO-REJEITADO','H','pendente',:PEN,
  format('select public.vincular_minha_conta(%L)::text', current_setting('sc008.exp')::jsonb ->> 'convite'),
  'DENY:42501',null,'convite invalido');
\o /dev/null
select set_config('sc008.exp2', pg_temp.check('H-GESTAO-REENVIA-CONVITE','H','gestor A',:GA,
  format('select public.criar_convite_vinculo(%L::uuid)::text', (current_setting('sc008.exp')::jsonb ->> 'responsavel_id')::uuid),'OK'), true) is not null as exp2;
\o
select pg_temp.check('H-TOKEN-ANTIGO-INVALIDO-APOS-REENVIO','H','pendente',:PEN,
  format('select public.vincular_minha_conta(%L)::text', current_setting('sc008.exp')::jsonb ->> 'convite'),
  'DENY:42501',null,'convite invalido');
select pg_temp.check('H-TOKEN-NOVO-ATIVA','H','pendente',:PEN,
  format('select public.vincular_minha_conta(%L)::text', current_setting('sc008.exp2')),'OK','true');
select pg_temp.check('H-REENVIO-SO-PELA-GESTAO','H','maria',:MAR,
  format('select public.criar_convite_vinculo(%L::uuid)::text', (current_setting('sc008.exp')::jsonb ->> 'responsavel_id')::uuid),
  'DENY:42501',null,'staff ativo requerido');

-- M12 (reaudit): a consumed invite whose cadastro is STILL pending (administrative
-- intervention, no session) must not bind a login. Distinct from H-CONVITE-DE-USO-UNICO,
-- where the identity is already refused before consumed_at is consulted.
\o /dev/null
select set_config('sc008.m12', pg_temp.check('H-M12-SETUP-RESPONSAVEL-PENDENTE','H','gestor A',:GA,
  pg_temp.sql_criar_responsavel('Consumido Antecipado','consumido@sc008qa.invalid'),'OK'), true) is not null as m12;
\o
insert into auth.users(id, email, email_confirmed_at) values
 ('e3000000-0000-0000-0000-00000000000d','consumido@sc008qa.invalid',now());
update public.usuario_vinculo_convites set consumed_at = now()
 where usuario_id = (current_setting('sc008.m12')::jsonb ->> 'responsavel_id')::uuid;
select pg_temp.assert_state('H-M12-CADASTRO-PENDENTE-E-CONVITE-CONSUMIDO','H',
  (select auth_user_id is null and ativo from public.usuarios where id = (current_setting('sc008.m12')::jsonb ->> 'responsavel_id')::uuid)
  and (select consumed_at is not null from public.usuario_vinculo_convites where usuario_id = (current_setting('sc008.m12')::jsonb ->> 'responsavel_id')::uuid),
  'fixture: cadastro pendente (auth_user_id null) + consumed_at set out of band');
select pg_temp.check('H-M12-CONVITE-CONSUMIDO-COM-CADASTRO-PENDENTE-REJEITADO','H','consumido',:CON,
  format('select public.vincular_minha_conta(%L)::text', current_setting('sc008.m12')::jsonb ->> 'convite'),
  'DENY:42501',null,'convite invalido');
select pg_temp.assert_state('H-M12-NENHUM-LOGIN-FOI-VINCULADO','H',
  (select auth_user_id is null from public.usuarios where id = (current_setting('sc008.m12')::jsonb ->> 'responsavel_id')::uuid),
  'auth_user_id still null after the refused activation');
-- ---------------------------------------------------------------------------
-- Evidence and gate.
-- ---------------------------------------------------------------------------
\echo 'SC-008 responsáveis (PKG-1):'
-- Evidence keeps the behavior and masks any 64-hex invite token (first 4 … last 4).
create function pg_temp.redact(p text) returns text language sql immutable as $r$
  select regexp_replace(coalesce(p, ''), '([0-9a-f]{4})[0-9a-f]{56}([0-9a-f]{4})', '\1…\2', 'g') $r$;
select id, criterion, actor, pg_temp.redact(expected) as expected, pg_temp.redact(observed) as observed,
  result, pg_temp.redact(left(detail, 120)) as detail from sc008_qa order by seq;
do $gate$
declare v_fail bigint; v_total bigint; v_crit text;
begin
  select count(*) filter (where result <> 'PASS'), count(*) into v_fail, v_total from sc008_qa;
  select string_agg(distinct criterion, ',' order by criterion) into v_crit from sc008_qa;
  if v_fail > 0 then raise exception 'SC008_RESPONSAVEIS gate: % of % checks failed', v_fail, v_total; end if;
  if v_crit <> '1,10,2,3,4,5,6,7,8,9,H' then raise exception 'SC008_RESPONSAVEIS gate: criteria covered %', v_crit; end if;
  if v_total < 60 then raise exception 'SC008_RESPONSAVEIS gate: expected at least 60 checks, got %', v_total; end if;
  raise notice 'SC008_RESPONSAVEIS: PASS (% checks, criteria %)', v_total, v_crit;
end $gate$;
rollback;

do $clean$
begin
  if exists (select 1 from public.tenants where id in ('e1000000-0000-0000-0000-000000000001','f1000000-0000-0000-0000-000000000001'))
     or exists (select 1 from auth.users where email like '%@sc008qa.invalid')
     or exists (select 1 from public.vinculos_responsavel_aluno)
     or exists (select 1 from public.usuario_vinculo_convites c join public.usuarios u on u.id = c.usuario_id where u.email like '%@sc008qa.invalid') then
    raise exception 'SC008_RESPONSAVEIS_CLEANUP: FAIL (fixtures persisted after rollback)';
  end if;
end $clean$;
\echo 'SC008_RESPONSAVEIS_CLEANUP: PASS'
