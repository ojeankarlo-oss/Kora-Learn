-- PKG-3 — functional/negative QA of SC-012 (notas, médias e boletim). Disposable
-- PostgreSQL only, after replay of 001–056. Every call is the database call the UI makes
-- (src/lib/apiNotas.js), as role authenticated (or anon) with the actor's JWT sub.
-- Two schools (A, B). ONE transaction, rolled back and verified.
-- Criteria:
--   R regras por ano/oferta configuráveis no planejamento e congeladas depois
--   1 professor atribuído lança nota (0–10, 2 casas; mesmo instrumento atualiza)
--   2 professor sem atribuição, gestão, aluno, anon e outra escola não lançam
--   3 professor revogado perde lançamento e leitura
--   4 leitura: aluno só a própria; responsável só aluno vinculado e elegível; outra escola nada
--   5 média do período e média final (aritmética simples, 2 casas, períodos válidos)
--   6 frequência correspondente ao período (ausente = falta; sem registro não conta)
--   7 nota ausente nunca vira zero; sem reprovação oficial automática
--   8 fechamento de período (gestão, em ordem, irreversível) congela notas
--   9 correção pós-fechamento: só gestão, com justificativa, trilha auditável
--  10 integração explícita e auditável com avaliação online (SC-011)
\set ON_ERROR_STOP on
begin;

create temp table sc012_qa (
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
  insert into sc012_qa(id, criterion, actor, expected, observed, result, detail)
  values (p_id, p_criterion, p_actor,
    p_expected || coalesce(' =' || p_expected_val, '') || coalesce(' msg=' || p_expected_msg, ''),
    v_observed || coalesce(' =' || r.val, ''),
    case when v_ok then 'PASS' else 'FAIL' end, r.msg);
  return r.val;
end $$;

create function pg_temp.assert_state(p_id text, p_criterion text, p_ok boolean, p_detail text) returns void
language sql as $$
  insert into sc012_qa(id, criterion, actor, expected, observed, result, detail)
  values (p_id, p_criterion, 'owner-state', 'TRUE', coalesce(p_ok::text, 'null'),
    case when coalesce(p_ok, false) then 'PASS' else 'FAIL' end, p_detail);
$$;

-- ---------------------------------------------------------------------------
-- Fixtures (synthetic, *.invalid). School A: unit, course C (MAT, POR) + course X
-- (FIS); year 2027 semestral (S1 Feb–Jun, S2 Jul–Dec) with class T; year 2028 (other
-- periods); gestor GA; teachers PA (MAT@T), PB (POR@T, revoked later), PX (none);
-- students S1 and S2 enrolled in T; guardians R1 (linked to S1), R2 (not linked),
-- R3 (linked to S1 but inactive). School B: gestor GB.
-- ---------------------------------------------------------------------------
insert into auth.users(id, email, email_confirmed_at) values
 ('5c300000-0000-0000-0000-000000000001','sc012-ga@sc012qa.invalid',now()),
 ('5c300000-0000-0000-0000-000000000002','sc012-pa@sc012qa.invalid',now()),
 ('5c300000-0000-0000-0000-000000000003','sc012-pb@sc012qa.invalid',now()),
 ('5c300000-0000-0000-0000-000000000004','sc012-px@sc012qa.invalid',now()),
 ('5c300000-0000-0000-0000-000000000005','sc012-s1@sc012qa.invalid',now()),
 ('5c300000-0000-0000-0000-000000000006','sc012-s2@sc012qa.invalid',now()),
 ('5c300000-0000-0000-0000-000000000007','sc012-r1@sc012qa.invalid',now()),
 ('5c300000-0000-0000-0000-000000000008','sc012-r2@sc012qa.invalid',now()),
 ('5c300000-0000-0000-0000-000000000009','sc012-r3@sc012qa.invalid',now()),
 ('5d300000-0000-0000-0000-000000000001','sc012-gb@sc012qa.invalid',now());
insert into public.tenants(id, nome, slug, ativo) values
 ('5c100000-0000-0000-0000-000000000001','SC012 QA Escola A','sc012-qa-a',true),
 ('5d100000-0000-0000-0000-000000000001','SC012 QA Escola B','sc012-qa-b',true);
insert into public.unidades(id, tenant_id, nome, ativo) values
 ('5c200000-0000-0000-0000-000000000001','5c100000-0000-0000-0000-000000000001','Sede A',true),
 ('5d200000-0000-0000-0000-000000000001','5d100000-0000-0000-0000-000000000001','Sede B',true);
insert into public.usuarios(id, auth_user_id, tenant_id, unidade_id, perfil, nome, email, ativo) values
 ('5c400000-0000-0000-0000-000000000001','5c300000-0000-0000-0000-000000000001','5c100000-0000-0000-0000-000000000001','5c200000-0000-0000-0000-000000000001','gestor','SC012 GA','sc012-ga@sc012qa.invalid',true),
 ('5c400000-0000-0000-0000-000000000002','5c300000-0000-0000-0000-000000000002','5c100000-0000-0000-0000-000000000001','5c200000-0000-0000-0000-000000000001','professor','SC012 PA','sc012-pa@sc012qa.invalid',true),
 ('5c400000-0000-0000-0000-000000000003','5c300000-0000-0000-0000-000000000003','5c100000-0000-0000-0000-000000000001','5c200000-0000-0000-0000-000000000001','professor','SC012 PB','sc012-pb@sc012qa.invalid',true),
 ('5c400000-0000-0000-0000-000000000004','5c300000-0000-0000-0000-000000000004','5c100000-0000-0000-0000-000000000001','5c200000-0000-0000-0000-000000000001','professor','SC012 PX','sc012-px@sc012qa.invalid',true),
 ('5c400000-0000-0000-0000-000000000005','5c300000-0000-0000-0000-000000000005','5c100000-0000-0000-0000-000000000001','5c200000-0000-0000-0000-000000000001','aluno','SC012 S1','sc012-s1@sc012qa.invalid',true),
 ('5c400000-0000-0000-0000-000000000006','5c300000-0000-0000-0000-000000000006','5c100000-0000-0000-0000-000000000001','5c200000-0000-0000-0000-000000000001','aluno','SC012 S2','sc012-s2@sc012qa.invalid',true),
 ('5c400000-0000-0000-0000-000000000007','5c300000-0000-0000-0000-000000000007','5c100000-0000-0000-0000-000000000001','5c200000-0000-0000-0000-000000000001','responsavel','SC012 R1','sc012-r1@sc012qa.invalid',true),
 ('5c400000-0000-0000-0000-000000000008','5c300000-0000-0000-0000-000000000008','5c100000-0000-0000-0000-000000000001','5c200000-0000-0000-0000-000000000001','responsavel','SC012 R2','sc012-r2@sc012qa.invalid',true),
 ('5c400000-0000-0000-0000-000000000009','5c300000-0000-0000-0000-000000000009','5c100000-0000-0000-0000-000000000001','5c200000-0000-0000-0000-000000000001','responsavel','SC012 R3','sc012-r3@sc012qa.invalid',true),
 ('5d400000-0000-0000-0000-000000000001','5d300000-0000-0000-0000-000000000001','5d100000-0000-0000-0000-000000000001','5d200000-0000-0000-0000-000000000001','gestor','SC012 GB','sc012-gb@sc012qa.invalid',true);
insert into public.cursos(id, tenant_id, nome, ativo) values
 ('5c500000-0000-0000-0000-000000000001','5c100000-0000-0000-0000-000000000001','SC012 Curso C',true),
 ('5c500000-0000-0000-0000-000000000002','5c100000-0000-0000-0000-000000000001','SC012 Curso X',true);
insert into public.disciplinas(id, curso_id, tenant_id, nome, ordem) values
 ('5c600000-0000-0000-0000-000000000001','5c500000-0000-0000-0000-000000000001','5c100000-0000-0000-0000-000000000001','MAT',1),
 ('5c600000-0000-0000-0000-000000000002','5c500000-0000-0000-0000-000000000001','5c100000-0000-0000-0000-000000000001','POR',2),
 ('5c600000-0000-0000-0000-000000000003','5c500000-0000-0000-0000-000000000002','5c100000-0000-0000-0000-000000000001','FIS',1);
insert into public.anos_letivos(id, tenant_id, nome, data_inicio, data_fim, regime) values
 ('5c700000-0000-0000-0000-000000000001','5c100000-0000-0000-0000-000000000001','SC012 2027','2027-02-01','2027-12-15','semestral'),
 ('5c700000-0000-0000-0000-000000000002','5c100000-0000-0000-0000-000000000001','SC012 2028','2028-02-01','2028-12-15','semestral');
insert into public.periodos_letivos(id, tenant_id, ano_letivo_id, ordem, nome, data_inicio, data_fim) values
 ('5c800000-0000-0000-0000-000000000001','5c100000-0000-0000-0000-000000000001','5c700000-0000-0000-0000-000000000001',1,'1º semestre','2027-02-01','2027-06-30'),
 ('5c800000-0000-0000-0000-000000000002','5c100000-0000-0000-0000-000000000001','5c700000-0000-0000-0000-000000000001',2,'2º semestre','2027-07-01','2027-12-15'),
 ('5c800000-0000-0000-0000-000000000009','5c100000-0000-0000-0000-000000000001','5c700000-0000-0000-0000-000000000002',1,'1º semestre 2028','2028-02-01','2028-06-30');
insert into public.turmas(id, tenant_id, curso_id, unidade_id, ano_letivo_id, nome, max_alunos, ativa) values
 ('5c900000-0000-0000-0000-000000000001','5c100000-0000-0000-0000-000000000001','5c500000-0000-0000-0000-000000000001','5c200000-0000-0000-0000-000000000001','5c700000-0000-0000-0000-000000000001','SC012 T',null,true);
insert into public.matriculas(id, tenant_id, usuario_id, curso_id, turma_id, unidade_id, situacao) values
 ('5ca00000-0000-0000-0000-000000000001','5c100000-0000-0000-0000-000000000001','5c400000-0000-0000-0000-000000000005','5c500000-0000-0000-0000-000000000001','5c900000-0000-0000-0000-000000000001','5c200000-0000-0000-0000-000000000001','ativa'),
 ('5ca00000-0000-0000-0000-000000000002','5c100000-0000-0000-0000-000000000001','5c400000-0000-0000-0000-000000000006','5c500000-0000-0000-0000-000000000001','5c900000-0000-0000-0000-000000000001','5c200000-0000-0000-0000-000000000001','ativa');
insert into public.vinculos_responsavel_aluno(tenant_id, responsavel_id, aluno_id, parentesco) values
 ('5c100000-0000-0000-0000-000000000001','5c400000-0000-0000-0000-000000000007','5c400000-0000-0000-0000-000000000005','mae'),
 ('5c100000-0000-0000-0000-000000000001','5c400000-0000-0000-0000-000000000009','5c400000-0000-0000-0000-000000000005','pai');
update public.usuarios set ativo = false where id = '5c400000-0000-0000-0000-000000000009';

\set GA '''5c300000-0000-0000-0000-000000000001'''
\set PA '''5c300000-0000-0000-0000-000000000002'''
\set PB '''5c300000-0000-0000-0000-000000000003'''
\set PX '''5c300000-0000-0000-0000-000000000004'''
\set S1 '''5c300000-0000-0000-0000-000000000005'''
\set S2 '''5c300000-0000-0000-0000-000000000006'''
\set R1 '''5c300000-0000-0000-0000-000000000007'''
\set R2 '''5c300000-0000-0000-0000-000000000008'''
\set R3 '''5c300000-0000-0000-0000-000000000009'''
\set GB '''5d300000-0000-0000-0000-000000000001'''
\set ANON 'null'

-- Exact UI calls (src/lib/apiNotas.js).
create function pg_temp.sql_nota(p_mat text, p_disc text, p_per text, p_instr text, p_nota text) returns text language sql as $$
  select format('select public.lancar_nota(%L::uuid, %L::uuid, %L::uuid, %L, %s)::text', p_mat, p_disc, p_per, p_instr, p_nota) $$;
create function pg_temp.sql_boletim(p_mat text) returns text language sql as $$
  select format('select public.boletim_matricula(%L::uuid)::text', p_mat) $$;
create function pg_temp.sql_fechar(p_per text) returns text language sql as $$
  select format('select public.fechar_periodo_letivo(%L::uuid)::text', p_per) $$;
create function pg_temp.sql_corrigir(p_nota text, p_valor text, p_just text) returns text language sql as $$
  select format('select public.corrigir_nota_fechada(%L::uuid, %s, %L)::text', p_nota, p_valor, p_just) $$;
create function pg_temp.sql_regras(p_ano text, p_min text, p_freq text, p_exige boolean) returns text language sql as $$
  select format('select public.configurar_regras_avaliacao(%L::uuid, %s, %s, %L)::text', p_ano, p_min, p_freq, p_exige) $$;
-- Report-card fields as text, to compare exactly.
create function pg_temp.sql_bol_campo(p_mat text, p_path text) returns text language sql as $$
  select format('select (public.boletim_matricula(%L::uuid) #>> %L)', p_mat, p_path) $$;
create function pg_temp.bol(p_sub uuid, p_mat text) returns jsonb language plpgsql as $$
declare r record; begin select * into r from pg_temp.act(p_sub, pg_temp.sql_boletim(p_mat)); return r.val::jsonb; end $$;

\set M1 '''5ca00000-0000-0000-0000-000000000001'''
\set M2 '''5ca00000-0000-0000-0000-000000000002'''
\set MAT '''5c600000-0000-0000-0000-000000000001'''
\set POR '''5c600000-0000-0000-0000-000000000002'''
\set FIS '''5c600000-0000-0000-0000-000000000003'''
\set P1 '''5c800000-0000-0000-0000-000000000001'''
\set P2 '''5c800000-0000-0000-0000-000000000002'''
\set P28 '''5c800000-0000-0000-0000-000000000009'''
\set ANO '''5c700000-0000-0000-0000-000000000001'''

-- Canonical assignments (SC-004 official RPC, by management).
select pg_temp.check('SETUP-ATRIBUI-PA-MAT','1','gestor A',:GA,
  format('select public.create_teacher_assignment(%L::uuid, %L::uuid, %L::uuid)::text','5c400000-0000-0000-0000-000000000002','5c900000-0000-0000-0000-000000000001',:MAT),'OK');
select set_config('sc012.atrib_pb', pg_temp.check('SETUP-ATRIBUI-PB-POR','3','gestor A',:GA,
  format('select public.create_teacher_assignment(%L::uuid, %L::uuid, %L::uuid)::text','5c400000-0000-0000-0000-000000000003','5c900000-0000-0000-0000-000000000001',:POR),'OK'), true) is not null as atrib_pb;

-- ---------------------------------------------------------------------------
-- R: rules per year, configurable while planning, frozen afterwards.
-- ---------------------------------------------------------------------------
select pg_temp.check('R-PADRAO-6-75-EXIGE','R','gestor A',:GA,
  format($q$select nota_minima_aprovacao || '|' || frequencia_minima || '|' || exige_frequencia from public.anos_letivos where id = %L$q$, :ANO),'OK','6.00|75.00|true');
select pg_temp.check('R-GESTAO-CONFIGURA-NO-PLANEJAMENTO','R','gestor A',:GA,pg_temp.sql_regras(:ANO,'6.5','75',true),'OK','true');
select pg_temp.check('R-GESTAO-VOLTA-PARA-6','R','gestor A',:GA,pg_temp.sql_regras(:ANO,'6','75',true),'OK','true');
select pg_temp.check('R-REGRA-INVALIDA','R','gestor A',:GA,pg_temp.sql_regras(:ANO,'11','75',true),'DENY:22023',null,'regras de avaliacao invalidas');
select pg_temp.check('R-PROFESSOR-NAO-CONFIGURA','R','prof A',:PA,pg_temp.sql_regras(:ANO,'5','70',true),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('R-OUTRA-ESCOLA-NAO-CONFIGURA','R','gestor B',:GB,pg_temp.sql_regras(:ANO,'5','70',true),'DENY:23514',null,'ano letivo nao encontrado nesta escola');
select pg_temp.check('R-SEM-NOTA-NO-PLANEJAMENTO','R','prof A',:PA,pg_temp.sql_nota(:M1,:MAT,:P1,'Prova 1','7'),
  'DENY:23514',null,'notas so podem ser lancadas com o ano letivo em andamento');
select pg_temp.check('SETUP-INICIA-ANO','R','gestor A',:GA,format('select public.alterar_situacao_ano_letivo(%L::uuid, %L)::text', :ANO, 'em_andamento'),'OK','true');
select pg_temp.check('R-REGRAS-CONGELADAS-APOS-INICIO','R','gestor A',:GA,pg_temp.sql_regras(:ANO,'5','75',true),
  'DENY:23514',null,'regras de avaliacao congeladas apos o inicio do ano letivo');
select pg_temp.check('R-UPDATE-DIRETO-TAMBEM-CONGELADO','R','gestor A',:GA,
  format('update public.anos_letivos set frequencia_minima = 50 where id = %L returning id::text', :ANO),
  'DENY:23514',null,'regras de avaliacao congeladas apos o inicio do ano letivo');

-- ---------------------------------------------------------------------------
-- 1. Authorized teacher launches grades.
-- ---------------------------------------------------------------------------
select set_config('sc012.n_prova1', pg_temp.check('C1-PA-LANCA-PROVA-1','1','prof A',:PA,pg_temp.sql_nota(:M1,:MAT,:P1,' Prova  1 ','7.5'),'OK'), true) is not null as n1;
select set_config('sc012.n_trab', pg_temp.check('C1-PA-LANCA-TRABALHO','1','prof A',:PA,pg_temp.sql_nota(:M1,:MAT,:P1,'Trabalho','8.25'),'OK'), true) is not null as n2;
select pg_temp.check('C1-MESMO-INSTRUMENTO-ATUALIZA','1','prof A',:PA,pg_temp.sql_nota(:M1,:MAT,:P1,'prova 1','7'),'OK',current_setting('sc012.n_prova1'));
select pg_temp.assert_state('C1-NOTA-DERIVADA-DA-MATRICULA-E-AUTORIA','1',
  (select n.aluno_id = '5c400000-0000-0000-0000-000000000005' and n.turma_id = '5c900000-0000-0000-0000-000000000001'
      and n.ano_letivo_id = '5c700000-0000-0000-0000-000000000001' and n.nota = 7.00 and n.instrumento = 'Prova 1'
      and n.origem = 'manual' and n.lancado_por = '5c400000-0000-0000-0000-000000000002'
      and n.atualizado_por = '5c400000-0000-0000-0000-000000000002'
     from public.notas n where n.id = current_setting('sc012.n_prova1')::uuid),
  'student/class/year derived from the enrollment; authorship from the session');
select pg_temp.check('C1-NOTA-ACIMA-DE-10','1','prof A',:PA,pg_temp.sql_nota(:M1,:MAT,:P1,'Extra','10.5'),
  'DENY:22023',null,'nota deve estar entre 0 e 10 com ate duas casas decimais');
select pg_temp.check('C1-NOTA-COM-3-CASAS','1','prof A',:PA,pg_temp.sql_nota(:M1,:MAT,:P1,'Extra','7.333'),
  'DENY:22023',null,'nota deve estar entre 0 e 10 com ate duas casas decimais');
select pg_temp.check('C1-PERIODO-DE-OUTRO-ANO','1','prof A',:PA,pg_temp.sql_nota(:M1,:MAT,:P28,'Prova','7'),
  'DENY:23514',null,'periodo fora do ano letivo da matricula');
select pg_temp.check('C1-INSERT-DIRETO-DADOS-FORJADOS-SAO-DERIVADOS','1','prof A',:PA,
  format('insert into public.notas(tenant_id, matricula_id, aluno_id, turma_id, ano_letivo_id, disciplina_id, periodo_letivo_id, instrumento, nota) values (%L,%L,%L,%L,%L,%L,%L,%L,%s) returning aluno_id::text',
    '5c100000-0000-0000-0000-000000000001', :M2, '5c400000-0000-0000-0000-000000000005','5c900000-0000-0000-0000-000000000001','5c700000-0000-0000-0000-000000000002', :MAT, :P1, 'Prova 1', '4'),
  'OK','5c400000-0000-0000-0000-000000000006');
select pg_temp.check('C1-COLUNA-NAO-EDITAVEL','1','prof A',:PA,
  format('update public.notas set lancado_por = null where id = %L returning id::text', current_setting('sc012.n_prova1')),
  'DENY:42501',null,'permission denied for table notas');
select pg_temp.check('C1-SEM-EXCLUSAO','1','prof A',:PA,
  format('delete from public.notas where id = %L returning id::text', current_setting('sc012.n_prova1')),
  'DENY:42501',null,'permission denied for table notas');
select pg_temp.check('C1-PB-LANCA-POR','3','prof B',:PB,pg_temp.sql_nota(:M1,:POR,:P1,'Prova','9'),'OK');

-- ---------------------------------------------------------------------------
-- 2. Nobody else launches (uniform refusal).
-- ---------------------------------------------------------------------------
select pg_temp.check('C2-PROFESSOR-SEM-ATRIBUICAO','2','prof X',:PX,pg_temp.sql_nota(:M1,:MAT,:P1,'Prova X','5'),
  'DENY:42501',null,'professor sem atribuicao ativa nesta turma e disciplina');
select pg_temp.check('C2-PA-EM-DISCIPLINA-NAO-ATRIBUIDA','2','prof A',:PA,pg_temp.sql_nota(:M1,:POR,:P1,'Prova X','5'),
  'DENY:42501',null,'professor sem atribuicao ativa nesta turma e disciplina');
select pg_temp.check('C2-PA-EM-DISCIPLINA-DE-OUTRO-CURSO','2','prof A',:PA,pg_temp.sql_nota(:M1,:FIS,:P1,'Prova X','5'),
  'DENY:42501',null,'professor sem atribuicao ativa nesta turma e disciplina');
select pg_temp.check('C2-PROFESSOR-MATRICULA-INEXISTENTE-RECUSA-UNIFORME','2','prof X',:PX,
  pg_temp.sql_nota('00000000-0000-0000-0000-000000000000',:MAT,:P1,'Prova X','5'),
  'DENY:42501',null,'professor sem atribuicao ativa nesta turma e disciplina');
select pg_temp.check('C2-GESTAO-NAO-LANCA','2','gestor A',:GA,pg_temp.sql_nota(:M1,:MAT,:P1,'Prova G','5'),
  'DENY:42501',null,'professor sem atribuicao ativa nesta turma e disciplina');
select pg_temp.check('C2-ALUNO-NAO-LANCA','2','aluno S1',:S1,pg_temp.sql_nota(:M1,:MAT,:P1,'Auto','10'),
  'DENY:42501',null,'professor sem atribuicao ativa nesta turma e disciplina');
select pg_temp.check('C2-RESPONSAVEL-NAO-LANCA','2','resp R1',:R1,pg_temp.sql_nota(:M1,:MAT,:P1,'Resp','10'),
  'DENY:42501',null,'professor sem atribuicao ativa nesta turma e disciplina');
select pg_temp.check('C2-ANON-NAO-LANCA','2','anon',:ANON,pg_temp.sql_nota(:M1,:MAT,:P1,'Anon','10'),
  'DENY:42501',null,'permission denied for function lancar_nota');
select pg_temp.check('C2-OUTRA-ESCOLA-NAO-LANCA','2','gestor B',:GB,pg_temp.sql_nota(:M1,:MAT,:P1,'B','10'),
  'DENY:42501',null,'professor sem atribuicao ativa nesta turma e disciplina');
select pg_temp.check('C2-ALUNO-UPDATE-DIRETO-SEM-EFEITO','2','aluno S1',:S1,
  format('with x as (update public.notas set nota = 10 where id = %L returning 1) select count(*)::text from x', current_setting('sc012.n_prova1')),'OK','0');

-- ---------------------------------------------------------------------------
-- 3. Revoked teacher loses launch and read.
-- ---------------------------------------------------------------------------
select pg_temp.check('C3-PB-LE-POR-ANTES','3','prof B',:PB,$q$select count(*)::text from public.notas$q$,'OK','1');
select pg_temp.check('C3-GESTAO-REVOGA-PB','3','gestor A',:GA,format('select public.revoke_teacher_assignment(%L::uuid)::text', current_setting('sc012.atrib_pb')),'OK','true');
select pg_temp.check('C3-PB-REVOGADO-NAO-LANCA','3','prof B',:PB,pg_temp.sql_nota(:M1,:POR,:P1,'Prova 2','10'),
  'DENY:42501',null,'professor sem atribuicao ativa nesta turma e disciplina');
select pg_temp.check('C3-PB-REVOGADO-NAO-ALTERA','3','prof B',:PB,
  $q$with x as (update public.notas set nota = 10 returning 1) select count(*)::text from x$q$,'OK','0');
select pg_temp.check('C3-PB-REVOGADO-NAO-LE','3','prof B',:PB,$q$select count(*)::text from public.notas$q$,'OK','0');
select pg_temp.assert_state('C3-NOTA-DO-REVOGADO-PRESERVADA','3',
  (select count(*) = 1 and min(nota) = 9 from public.notas where disciplina_id = '5c600000-0000-0000-0000-000000000002'),
  'history kept, unchanged');

-- ---------------------------------------------------------------------------
-- Attendance (SC-010 data) recorded by the assigned teacher through RLS.
-- MAT, S1: S1 lessons 03-01 presente, 03-08 ausente, 03-15 justificada, 03-22 (no row);
-- S2 lessons 1-3 presente. S2 lessons 08-02 and 08-09 presente for S1 only.
-- ---------------------------------------------------------------------------
do $att$
declare d date; r uuid; i int := 0;
begin
  perform set_config('request.jwt.claim.sub', '5c300000-0000-0000-0000-000000000002', true);
  perform set_config('request.jwt.claims', json_build_object('sub','5c300000-0000-0000-0000-000000000002','role','authenticated')::text, true);
  set local role authenticated;
  foreach d in array array['2027-03-01','2027-03-08','2027-03-15','2027-03-22','2027-08-02','2027-08-09']::date[] loop
    i := i + 1;
    insert into public.registros_aula(tenant_id, turma_id, disciplina_id, professor_id, data_aula)
    values ('5c100000-0000-0000-0000-000000000001','5c900000-0000-0000-0000-000000000001','5c600000-0000-0000-0000-000000000001','5c400000-0000-0000-0000-000000000002', d)
    returning id into r;
    if i in (1, 5, 6) then
      insert into public.presencas(tenant_id, registro_aula_id, usuario_id, situacao) values ('5c100000-0000-0000-0000-000000000001', r, '5c400000-0000-0000-0000-000000000005', 'presente');
    elsif i = 2 then
      insert into public.presencas(tenant_id, registro_aula_id, usuario_id, situacao) values ('5c100000-0000-0000-0000-000000000001', r, '5c400000-0000-0000-0000-000000000005', 'ausente');
    elsif i = 3 then
      insert into public.presencas(tenant_id, registro_aula_id, usuario_id, situacao) values ('5c100000-0000-0000-0000-000000000001', r, '5c400000-0000-0000-0000-000000000005', 'justificada');
    end if;
    if i <= 3 then
      insert into public.presencas(tenant_id, registro_aula_id, usuario_id, situacao) values ('5c100000-0000-0000-0000-000000000001', r, '5c400000-0000-0000-0000-000000000006', 'presente');
    end if;
  end loop;
  reset role;
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', '', true);
end $att$;

-- ---------------------------------------------------------------------------
-- 10. Explicit, auditable SC-011 import (graded attempt of S1 in a MAT assessment of T).
-- ---------------------------------------------------------------------------
insert into public.avaliacoes(id, tenant_id, curso_id, disciplina_id, turma_id, titulo, situacao, criado_por) values
 ('5cb00000-0000-0000-0000-000000000001','5c100000-0000-0000-0000-000000000001','5c500000-0000-0000-0000-000000000001','5c600000-0000-0000-0000-000000000001','5c900000-0000-0000-0000-000000000001','Prova online MAT','publicada','5c400000-0000-0000-0000-000000000002');
insert into public.avaliacao_tentativas(id, tenant_id, avaliacao_id, matricula_id, usuario_id, numero_tentativa, situacao, nota, nota_maxima, percentual, aprovada) values
 ('5cc00000-0000-0000-0000-000000000001','5c100000-0000-0000-0000-000000000001','5cb00000-0000-0000-0000-000000000001',:M1,'5c400000-0000-0000-0000-000000000005',1,'corrigida',17,20,85.00,true),
 ('5cc00000-0000-0000-0000-000000000002','5c100000-0000-0000-0000-000000000001','5cb00000-0000-0000-0000-000000000001',:M2,'5c400000-0000-0000-0000-000000000006',1,'enviada',3,10,null,null);
select pg_temp.assert_state('C10-NADA-IMPORTADO-AUTOMATICAMENTE','10',
  not exists (select 1 from public.notas where avaliacao_tentativa_id is not null and tenant_id = '5c100000-0000-0000-0000-000000000001'), 'no grade appears without the explicit import');
select set_config('sc012.n_online', pg_temp.check('C10-PA-IMPORTA-TENTATIVA-CORRIGIDA','10','prof A',:PA,
  format('select public.importar_nota_avaliacao(%L::uuid, %L::uuid, %L)::text','5cc00000-0000-0000-0000-000000000001',:P2,'Prova online'),'OK'), true) is not null as n_online;
select pg_temp.assert_state('C10-IMPORTACAO-RASTREAVEL','10',
  (select n.nota = 8.50 and n.origem = 'avaliacao_online' and n.avaliacao_tentativa_id = '5cc00000-0000-0000-0000-000000000001'
      and n.periodo_letivo_id = '5c800000-0000-0000-0000-000000000002' and n.lancado_por = '5c400000-0000-0000-0000-000000000002'
     from public.notas n where n.id = current_setting('sc012.n_online')::uuid),
  '85 % -> 8.50, origin and attempt recorded');
select pg_temp.check('C10-REIMPORTAR-RECUSADO','10','prof A',:PA,
  format('select public.importar_nota_avaliacao(%L::uuid, %L::uuid, %L)::text','5cc00000-0000-0000-0000-000000000001',:P2,'Outra'),
  'DENY:23505',null,'tentativa ja importada ou instrumento ja usado neste periodo');
select pg_temp.check('C10-TENTATIVA-SEM-CORRECAO','10','prof A',:PA,
  format('select public.importar_nota_avaliacao(%L::uuid, %L::uuid, %L)::text','5cc00000-0000-0000-0000-000000000002',:P2,'Prova online'),
  'DENY:23514',null,'tentativa incompativel ou sem correcao concluida');
select pg_temp.check('C10-IMPORTADA-NAO-EDITAVEL','10','prof A',:PA,
  format('update public.notas set nota = 10 where id = %L returning id::text', current_setting('sc012.n_online')),
  'DENY:23514',null,'nota importada da avaliacao online nao pode ser alterada');
select pg_temp.check('C10-INSERT-DIRETO-VALOR-FORJADO','10','prof A',:PA,
  format('insert into public.notas(tenant_id, matricula_id, aluno_id, turma_id, ano_letivo_id, disciplina_id, periodo_letivo_id, instrumento, nota, origem, avaliacao_tentativa_id) values (%L,%L,%L,%L,%L,%L,%L,%L,%s,%L,%L) returning id::text',
    '5c100000-0000-0000-0000-000000000001', :M1, :M1, :M1, :M1, :MAT, :P1, 'Forjada', '10', 'avaliacao_online', '5cc00000-0000-0000-0000-000000000001'),
  'DENY:23514',null,'nota importada difere do resultado da tentativa');
select pg_temp.check('C10-PROFESSOR-SEM-ESCOPO-NAO-IMPORTA','10','prof X',:PX,
  format('select public.importar_nota_avaliacao(%L::uuid, %L::uuid, %L)::text','5cc00000-0000-0000-0000-000000000001',:P1,'X'),
  'DENY:23514',null,'tentativa incompativel ou sem correcao concluida');

-- ---------------------------------------------------------------------------
-- 4. Reading: student own only; eligible linked guardian only; other school nothing.
-- ---------------------------------------------------------------------------
select pg_temp.check('C4-ALUNO-S1-VE-SO-AS-PROPRIAS','4','aluno S1',:S1,$q$select count(*)::text || '|' || count(distinct aluno_id)::text from public.notas$q$,'OK','4|1');
select pg_temp.check('C4-ALUNO-S2-NAO-VE-S1','4','aluno S2',:S2,
  $q$select count(*)::text from public.notas where aluno_id = '5c400000-0000-0000-0000-000000000005'$q$,'OK','0');
select pg_temp.check('C4-RESPONSAVEL-VINCULADO-VE','4','resp R1',:R1,$q$select count(*)::text from public.notas$q$,'OK','4');
select pg_temp.check('C4-RESPONSAVEL-NAO-VINCULADO-NAO-VE','4','resp R2',:R2,$q$select count(*)::text from public.notas$q$,'OK','0');
select pg_temp.check('C4-RESPONSAVEL-INATIVO-NAO-VE','4','resp R3 inativo',:R3,$q$select count(*)::text from public.notas$q$,'OK','0');
select pg_temp.check('C4-OUTRA-ESCOLA-NAO-VE','4','gestor B',:GB,$q$select count(*)::text from public.notas$q$,'OK','0');
select pg_temp.check('C4-PROFESSOR-VE-SO-A-PROPRIA-DISCIPLINA','4','prof A',:PA,
  $q$select count(*)::text || '|' || string_agg(distinct disciplina_id::text, ',') from public.notas$q$,'OK','4|5c600000-0000-0000-0000-000000000001');
select pg_temp.check('C4-BOLETIM-ALUNO-PROPRIO','4','aluno S1',:S1,pg_temp.sql_bol_campo(:M1,'{aluno}'),'OK','SC012 S1');
select pg_temp.check('C4-BOLETIM-RESPONSAVEL-VINCULADO','4','resp R1',:R1,pg_temp.sql_bol_campo(:M1,'{aluno}'),'OK','SC012 S1');
select pg_temp.check('C4-BOLETIM-GESTAO','4','gestor A',:GA,pg_temp.sql_bol_campo(:M2,'{aluno}'),'OK','SC012 S2');
select pg_temp.check('C4-BOLETIM-ALUNO-DE-OUTRO','4','aluno S2',:S2,pg_temp.sql_boletim(:M1),'DENY:42501',null,'boletim nao disponivel');
select pg_temp.check('C4-BOLETIM-RESPONSAVEL-NAO-VINCULADO','4','resp R2',:R2,pg_temp.sql_boletim(:M1),'DENY:42501',null,'boletim nao disponivel');
select pg_temp.check('C4-BOLETIM-RESPONSAVEL-INATIVO','4','resp R3 inativo',:R3,pg_temp.sql_boletim(:M1),'DENY:42501',null,'boletim nao disponivel');
select pg_temp.check('C4-BOLETIM-OUTRA-ESCOLA','4','gestor B',:GB,pg_temp.sql_boletim(:M1),'DENY:42501',null,'boletim nao disponivel');
select pg_temp.check('C4-BOLETIM-PROFESSOR','4','prof A',:PA,pg_temp.sql_boletim(:M1),'DENY:42501',null,'boletim nao disponivel');
select pg_temp.check('C4-BOLETIM-INEXISTENTE-RECUSA-UNIFORME','4','aluno S1',:S1,pg_temp.sql_boletim('00000000-0000-0000-0000-000000000000'),'DENY:42501',null,'boletim nao disponivel');
select pg_temp.check('C4-BOLETIM-ANON','4','anon',:ANON,pg_temp.sql_boletim(:M1),'DENY:42501',null,'permission denied for function boletim_matricula');
select pg_temp.check('C4-PERIODOS-PROFESSOR-ATRIBUIDO','4','prof A',:PA,
  format($q$select string_agg(ordem || ':' || fechado, ',' order by ordem) from public.periodos_da_turma(%L::uuid)$q$, '5c900000-0000-0000-0000-000000000001'),'OK','1:false,2:false');
select pg_temp.check('C4-PERIODOS-PROFESSOR-SEM-ATRIBUICAO','4','prof X',:PX,
  format($q$select count(*)::text from public.periodos_da_turma(%L::uuid)$q$, '5c900000-0000-0000-0000-000000000001'),'DENY:42501',null,'turma nao disponivel');

-- ---------------------------------------------------------------------------
-- S2: MAT P1 = 4 (forged direct insert above); MAT P2 to be launched; POR none.
-- ---------------------------------------------------------------------------
select pg_temp.check('SETUP-S2-MAT-P2','5','prof A',:PA,pg_temp.sql_nota(:M2,:MAT,:P2,'Prova 2','5'),'OK');
select pg_temp.check('SETUP-S1-MAT-P2','5','prof A',:PA,pg_temp.sql_nota(:M1,:MAT,:P2,'Prova 2','5'),'OK');

-- ---------------------------------------------------------------------------
-- 5/6/7 while periods are open: partial view, never zero, no official result.
-- ---------------------------------------------------------------------------
select pg_temp.assert_state('C5-MEDIA-P1-PARCIAL-S1','5',
  (pg_temp.bol(:S1,:M1) #>> '{disciplinas,0,periodos,0,media}') = '7.63', 'P1 MAT S1 = round((7 + 8.25)/2, 2) = 7.63');
select pg_temp.assert_state('C5-MEDIA-P2-COM-IMPORTADA','5',
  (pg_temp.bol(:S1,:M1) #>> '{disciplinas,0,periodos,1,media}') = '6.75', 'P2 MAT S1 = (5 + 8.5)/2 = 6.75');
select pg_temp.assert_state('C6-FREQUENCIA-P1-S1','6',
  (select b #>> '{disciplinas,0,periodos,0,aulas_registradas}' = '3' and b #>> '{disciplinas,0,periodos,0,faltas}' = '1'
     and b #>> '{disciplinas,0,periodos,0,frequencia}' = '66.67' from pg_temp.bol(:S1,:M1) b),
  'P1: 4 lessons, 3 with a presence row (presente, ausente, justificada) -> 1 absence, 66.67 %; the lesson without a row is not counted');
select pg_temp.assert_state('C6-FREQUENCIA-P2-S1','6',
  (select b #>> '{disciplinas,0,periodos,1,aulas_registradas}' = '2' and b #>> '{disciplinas,0,periodos,1,frequencia}' = '100.00'
     from pg_temp.bol(:S1,:M1) b), 'P2: only lessons dated inside P2 are counted');
select pg_temp.assert_state('C7-SEM-NOTA-NAO-E-ZERO','7',
  (select b #> '{disciplinas,1,periodos,1,media}' = 'null'::jsonb and b #>> '{disciplinas,1,periodos,1,notas_lancadas}' = '0'
     and b #> '{disciplinas,1,periodos,1,frequencia}' = 'null'::jsonb
     from pg_temp.bol(:S1,:M1) b), 'POR P2 without grade or lessons: media null, frequency null (never 0)');
select pg_temp.assert_state('C7-EM-CURSO-SEM-RESULTADO-OFICIAL','7',
  (select b ->> 'resultado' = 'em_curso' and b #> '{disciplinas,0,media_final}' = 'null'::jsonb
     and b #>> '{disciplinas,0,situacao}' = 'em_curso' from pg_temp.bol(:S1,:M1) b), 'open periods: no final mean, no result');

-- ---------------------------------------------------------------------------
-- 8. Closing (management, in order, irreversible) freezes grades.
-- ---------------------------------------------------------------------------
select pg_temp.check('C8-PROFESSOR-NAO-FECHA','8','prof A',:PA,pg_temp.sql_fechar(:P1),'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C8-OUTRA-ESCOLA-NAO-FECHA','8','gestor B',:GB,pg_temp.sql_fechar(:P1),'DENY:23514',null,'periodo letivo nao encontrado nesta escola');
select pg_temp.check('C8-FORA-DE-ORDEM','8','gestor A',:GA,pg_temp.sql_fechar(:P2),'DENY:23514',null,'feche antes os periodos anteriores');
select pg_temp.check('C8-GESTAO-FECHA-P1','8','gestor A',:GA,pg_temp.sql_fechar(:P1),'OK','true');
select pg_temp.check('C8-JA-FECHADO','8','gestor A',:GA,pg_temp.sql_fechar(:P1),'DENY:23505',null,'periodo ja fechado');
select pg_temp.check('C8-PROFESSOR-NAO-LANCA-EM-FECHADO','8','prof A',:PA,pg_temp.sql_nota(:M1,:MAT,:P1,'Recuperação','10'),
  'DENY:23514',null,'periodo fechado: correcao somente pela gestao com justificativa');
select pg_temp.check('C8-PROFESSOR-NAO-ALTERA-FECHADA','8','prof A',:PA,pg_temp.sql_nota(:M1,:MAT,:P1,'Prova 1','10'),
  'DENY:23514',null,'periodo fechado: correcao somente pela gestao com justificativa');
select pg_temp.check('C8-UPDATE-DIRETO-EM-FECHADA','8','prof A',:PA,
  format('update public.notas set nota = 10 where id = %L returning id::text', current_setting('sc012.n_trab')),
  'DENY:23514',null,'periodo fechado: correcao somente pela gestao com justificativa');
select pg_temp.check('C8-FECHAMENTO-SEM-EXCLUSAO','8','gestor A',:GA,
  format('delete from public.fechamentos_periodo where periodo_letivo_id = %L returning 1', :P1),'DENY:42501',null,'permission denied for table fechamentos_periodo');
select pg_temp.check('C8-PERIODOS-MOSTRA-FECHADO','8','prof A',:PA,
  format($q$select string_agg(ordem || ':' || fechado, ',' order by ordem) from public.periodos_da_turma(%L::uuid)$q$, '5c900000-0000-0000-0000-000000000001'),'OK','1:true,2:false');

-- ---------------------------------------------------------------------------
-- 9. Correction after closing: management only, justified, audited.
-- ---------------------------------------------------------------------------
select pg_temp.check('C9-PROFESSOR-NAO-CORRIGE','9','prof A',:PA,pg_temp.sql_corrigir(current_setting('sc012.n_trab'),'9','Erro de digitação na planilha do professor'),
  'DENY:42501',null,'gestao ativa da escola requerida');
select pg_temp.check('C9-JUSTIFICATIVA-CURTA','9','gestor A',:GA,pg_temp.sql_corrigir(current_setting('sc012.n_trab'),'9','erro'),
  'DENY:22023',null,'justificativa obrigatoria (minimo 15 caracteres)');
select pg_temp.check('C9-OUTRA-ESCOLA','9','gestor B',:GB,pg_temp.sql_corrigir(current_setting('sc012.n_trab'),'9','Erro de digitação na planilha do professor'),
  'DENY:23514',null,'nota nao encontrada nesta escola');
select pg_temp.check('C9-PERIODO-ABERTO-USA-LANCAMENTO-REGULAR','9','gestor A',:GA,pg_temp.sql_corrigir(current_setting('sc012.n_online'),'9','Erro de digitação na planilha do professor'),
  'DENY:23514',null,'periodo aberto: altere pelo lancamento regular');
select pg_temp.check('C9-GESTAO-CORRIGE-COM-JUSTIFICATIVA','9','gestor A',:GA,pg_temp.sql_corrigir(current_setting('sc012.n_trab'),'9','Erro de digitação na planilha do professor'),'OK','true');
select pg_temp.assert_state('C9-TRILHA-AUDITAVEL','9',
  (select c.valor_anterior = 8.25 and c.valor_novo = 9.00 and c.corrigido_por = '5c400000-0000-0000-0000-000000000001'
      and c.justificativa = 'Erro de digitação na planilha do professor'
     from public.notas_correcoes c where c.nota_id = current_setting('sc012.n_trab')::uuid)
  and (select n.nota = 9.00 and n.atualizado_por = '5c400000-0000-0000-0000-000000000001' and n.lancado_por = '5c400000-0000-0000-0000-000000000002'
     from public.notas n where n.id = current_setting('sc012.n_trab')::uuid),
  'previous/new value, author and reason recorded; grade updated; original author kept');
select pg_temp.check('C9-GESTAO-LE-TRILHA','9','gestor A',:GA,$q$select count(*)::text from public.notas_correcoes$q$,'OK','1');
select pg_temp.check('C9-PROFESSOR-NAO-LE-TRILHA','9','prof A',:PA,$q$select count(*)::text from public.notas_correcoes$q$,'OK','0');
select pg_temp.check('C9-TRILHA-NAO-GRAVAVEL-DIRETAMENTE','9','gestor A',:GA,
  format('insert into public.notas_correcoes(tenant_id, nota_id, valor_anterior, valor_novo, justificativa, corrigido_por) values (%L,%L,9,10,%L,%L) returning id::text',
    '5c100000-0000-0000-0000-000000000001', current_setting('sc012.n_trab'), 'Tentativa de forjar a trilha', '5c400000-0000-0000-0000-000000000001'),
  'DENY:42501',null,'permission denied for table notas_correcoes');
select pg_temp.assert_state('C9-SEM-ALTERACAO-RETROATIVA-INDEVIDA','9',
  (select count(*) = 1 from public.notas_correcoes where tenant_id = '5c100000-0000-0000-0000-000000000001') and
  (select string_agg(nota::text, ',' order by instrumento) from public.notas
    where matricula_id = '5ca00000-0000-0000-0000-000000000001' and periodo_letivo_id = '5c800000-0000-0000-0000-000000000001'
      and disciplina_id = '5c600000-0000-0000-0000-000000000001') = '7.00,9.00',
  'closed P1 grades changed only through the single audited correction');

-- ---------------------------------------------------------------------------
-- 5/7 after closing every period: final means, statuses, never an automatic failure.
-- ---------------------------------------------------------------------------
select pg_temp.check('C8-GESTAO-FECHA-P2','8','gestor A',:GA,pg_temp.sql_fechar(:P2),'OK','true');
select pg_temp.assert_state('C5-MEDIA-FINAL-S1-MAT','5',
  (select b #>> '{disciplinas,0,periodos,0,media}' = '8.00' and b #>> '{disciplinas,0,media_final}' = '7.38'
     and b #>> '{disciplinas,0,frequencia_final}' = '80.00' and b #>> '{disciplinas,0,situacao}' = 'aprovado_na_disciplina'
     from pg_temp.bol(:S1,:M1) b),
  'P1 (7 + 9)/2 = 8.00; final (8.00 + 6.75)/2 = 7.375 -> 7.38; attendance 4/5 = 80 % >= 75 %');
select pg_temp.assert_state('C7-DISCIPLINA-SEM-NOTA-PENDENTE','7',
  (select b #>> '{disciplinas,1,situacao}' = 'pendente' and b #> '{disciplinas,1,media_final}' = 'null'::jsonb
     and b ->> 'resultado' = 'pendente_de_analise' from pg_temp.bol(:S1,:M1) b),
  'POR P2 closed without grade: pending, no final mean, overall result pending (not failed)');
select pg_temp.assert_state('C7-ABAIXO-DA-MEDIA-NAO-E-REPROVACAO','7',
  (select b #>> '{disciplinas,0,media_final}' = '4.50' and b #>> '{disciplinas,0,situacao}' = 'abaixo_da_media'
     and b ->> 'resultado' = 'pendente_de_analise' and b::text !~ 'reprovad' from pg_temp.bol(:GA,:M2) b),
  'S2 MAT final 4.50 < 6: abaixo_da_media (recovery/council outside the MVP); no official failure');
select pg_temp.assert_state('C7-REGRAS-NO-BOLETIM','R',
  (select b #>> '{ano_letivo,nota_minima_aprovacao}' = '6.00' and b #>> '{ano_letivo,frequencia_minima}' = '75.00'
     from pg_temp.bol(:R1,:M1) b), 'frozen year rules are shown on the report card');

-- ---------------------------------------------------------------------------
-- Evidence and gate.
-- ---------------------------------------------------------------------------
\echo 'SC-012 notas, médias e boletim (PKG-3):'
select id, criterion, actor, expected, observed, result, left(detail, 120) as detail from sc012_qa order by seq;
do $gate$
declare v_fail bigint; v_total bigint; v_crit text;
begin
  select count(*) filter (where result <> 'PASS'), count(*) into v_fail, v_total from sc012_qa;
  select string_agg(distinct criterion, ',' order by criterion) into v_crit from sc012_qa;
  if v_fail > 0 then raise exception 'SC012_PKG3 gate: % of % checks failed', v_fail, v_total; end if;
  if v_crit <> '1,10,2,3,4,5,6,7,8,9,R' then raise exception 'SC012_PKG3 gate: criteria covered %', v_crit; end if;
  if v_total <> 99 then raise exception 'SC012_PKG3 gate: expected 99 checks, got %', v_total; end if;
  raise notice 'SC012_PKG3: PASS (% checks, criteria %)', v_total, v_crit;
end $gate$;
rollback;

do $clean$
begin
  if exists (select 1 from public.tenants where id in ('5c100000-0000-0000-0000-000000000001','5d100000-0000-0000-0000-000000000001'))
     or exists (select 1 from auth.users where email like '%@sc012qa.invalid') then
    raise exception 'SC012_PKG3_CLEANUP: FAIL (fixtures persisted after rollback)';
  end if;
end $clean$;
\echo 'SC012_PKG3_CLEANUP: PASS'
