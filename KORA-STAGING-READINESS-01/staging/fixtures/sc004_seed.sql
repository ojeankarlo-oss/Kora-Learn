-- ============================================================================
-- KORA STAGING-SC004-01 — seed SINTÉTICO complementar do SC-004 (idempotente).
-- Pré-requisitos: migrations 001-052 e academic_seed.sql já aplicados.
-- Executado como role "postgres" do stack DESCARTÁVEL. Usa prefixos próprios
-- (ab/ac/ad) para não alterar o checksum do seed acadêmico.
--
-- Estado deixado para as jornadas:
--   * profA1 NÃO tem atribuição canônica (só o vínculo legado professores_turmas):
--     a jornada do gestor A cria a atribuição pela interface.
--   * profA2 -> Turma A2 / Matemática A  (alunoA2)          [ab..01]
--   * profA2 -> Turma A3 / Matemática A  (turma SEM alunos)  [ab..02]
--   * profB1 -> Turma B1 / Matemática B  (alunoB1)          [ab..03]
--   * Disciplina extra no curso A: Português Sintética A    [ac..01]
-- NUNCA executar em banco com dados não sintéticos: a trava abaixo aborta.
-- ============================================================================
\set ON_ERROR_STOP on
begin;

\ir seed_guard.sql
do $$
begin
  perform pg_temp.kora_stg_assert_seed_target();
  if (select count(*) from public.tenants where slug in ('kora-stg-escola-alfa','kora-stg-escola-beta')) <> 2 then
    raise exception 'KORA-STG SC004 SEED ABORT: academic_seed.sql ausente; rode-o antes';
  end if;
  if to_regprocedure('public.create_teacher_assignment(uuid,uuid,uuid)') is null
     or to_regclass('public.atribuicoes_academicas_professor') is null then
    raise exception 'KORA-STG SC004 SEED ABORT: migrations SC-004 (042+) ausentes';
  end if;
end $$;

insert into public.disciplinas(id,curso_id,tenant_id,nome) values
 ('ac000000-0000-4000-8000-000000000001','f4000000-0000-4000-8000-000000000001','f1000000-0000-4000-8000-000000000001','Português Sintética A')
on conflict (id) do nothing;

insert into public.turmas(id,tenant_id,curso_id,unidade_id,nome) values
 ('ad000000-0000-4000-8000-000000000001','f1000000-0000-4000-8000-000000000001','f4000000-0000-4000-8000-000000000001','f2000000-0000-4000-8000-000000000001','Turma A3 sem alunos')
on conflict (id) do nothing;

-- Atribuições canônicas iniciais (inseridas pelo owner do stack descartável; na
-- interface, o gestor usa create_teacher_assignment). Idempotente pelo id.
insert into public.atribuicoes_academicas_professor(id,tenant_id,professor_id,turma_id,disciplina_id) values
 ('ab000000-0000-4000-8000-000000000001','f1000000-0000-4000-8000-000000000001','f3000000-0000-4000-8000-000000000003','f6000000-0000-4000-8000-000000000002','f5000000-0000-4000-8000-000000000001'),
 ('ab000000-0000-4000-8000-000000000002','f1000000-0000-4000-8000-000000000001','f3000000-0000-4000-8000-000000000003','ad000000-0000-4000-8000-000000000001','f5000000-0000-4000-8000-000000000001'),
 ('ab000000-0000-4000-8000-000000000003','f1000000-0000-4000-8000-000000000002','f3000000-0000-4000-8000-000000000012','f6000000-0000-4000-8000-000000000003','f5000000-0000-4000-8000-000000000002')
on conflict (id) do nothing;

do $$
begin
  if (select count(*) from public.atribuicoes_academicas_professor
       where id::text like 'ab000000-%' and ativo) <> 3 then
    raise exception 'KORA-STG SC004 SEED ABORT: atribuições sintéticas iniciais incompletas';
  end if;
  if exists (select 1 from public.atribuicoes_academicas_professor
       where professor_id = 'f3000000-0000-4000-8000-000000000002' and ativo) then
    raise exception 'KORA-STG SC004 SEED ABORT: profA1 não pode começar com atribuição canônica ativa';
  end if;
end $$;

commit;

select 'KORA_STG_SC004_SEED|' || md5(string_agg(x, '|' order by x)) as checksum from (
  select 'D'||id||curso_id from public.disciplinas where id::text like 'ac000000-%'
  union all select 'R'||id||curso_id from public.turmas where id::text like 'ad000000-%'
  union all select 'A'||id||professor_id||turma_id||disciplina_id from public.atribuicoes_academicas_professor where id::text like 'ab000000-%'
) s(x);
