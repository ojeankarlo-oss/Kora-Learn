-- KORA LEARN — Migration 055: SC-009 (cadastro de estudantes e matrícula oficial)
-- PKG-2. Forward-only and additive. Historical migrations 001–054 are untouched.
--
-- Scope (and nothing else):
--   1. public.cadastrar_estudante — management creates a student (usuarios.perfil
--      'aluno', no login yet) and receives the single-use 24 h invite of the existing
--      039 model (criar_convite_vinculo / vincular_minha_conta), like criar_responsavel
--      (054). No new identity mechanism.
--   2. public.matriculas.ano_letivo_id — nullable, tenant-aware link (composite FK) to
--      the SC-005 school year, always derived from the class by trigger (never from the
--      client). Legacy enrollments keep NULL: no backfill.
--   3. public.matricular_estudante — official enrollment of an active student of the
--      school in an active class of an open SC-005 year: school, course, unit, class
--      and year are taken from the class; initial situacao 'ativa'.
--   4. Integrity trigger on matriculas (every writer, official RPC or legacy path):
--      class capacity (max_alunos) under a row lock on the class, year/course/class
--      state for year-linked classes, derived ano_letivo_id. Duplicates are structural:
--      the existing unique (usuario_id, curso_id, turma_id) plus a new partial unique
--      index "one active enrollment per student, course and school year".
--
-- Concurrency: the trigger takes SELECT ... FOR UPDATE on the class row before
-- counting active enrollments, so two sessions racing for the last seat are
-- serialised; under READ COMMITTED the second one counts after the first commits and
-- is refused. REPEATABLE READ would count on a stale snapshot, so the trigger refuses
-- to place an enrollment in a capped class under that isolation level (fail closed);
-- SERIALIZABLE is protected by the engine.
--
-- Not touched: existing policies and grants (matriculas_staff, matriculas_select_self,
-- SC-008 portal policies), SC-004 assignments, SC-005 calendars, Payments, grades
-- (SC-012). Teachers, students, guardians and anon get nothing new.

-- One transaction: a failed preflight or postcondition leaves nothing behind.
BEGIN;

-- ---------------------------------------------------------------------------
-- 0. Preflight (fail closed)
-- ---------------------------------------------------------------------------
DO $preflight$
BEGIN
  IF to_regclass('public.matriculas') IS NULL OR to_regclass('public.turmas') IS NULL
     OR to_regclass('public.anos_letivos') IS NULL OR to_regclass('public.usuarios') IS NULL
     OR to_regprocedure('public.criar_convite_vinculo(uuid)') IS NULL
     OR to_regprocedure('public.criar_responsavel(text,text,text,text,uuid)') IS NULL
     OR to_regprocedure('public.current_tenant_id()') IS NULL
     OR to_regprocedure('public.is_staff()') IS NULL THEN
    RAISE EXCEPTION 'KORA 055: prerequisite schema (039/053/054) is incomplete' USING ERRCODE = '3F000';
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns
             WHERE table_schema = 'public' AND table_name = 'matriculas' AND column_name = 'ano_letivo_id')
     OR to_regprocedure('public.matricular_estudante(uuid,uuid)') IS NOT NULL THEN
    RAISE EXCEPTION 'KORA 055: SC-009 objects already exist' USING ERRCODE = '42P07';
  END IF;
  IF to_regclass('public.anos_letivos_id_tenant_key_sc005') IS NULL
     OR to_regclass('public.matriculas_id_tenant_key_sc003') IS NULL THEN
    RAISE EXCEPTION 'KORA 055: tenant keys of 040/053 are missing' USING ERRCODE = '3F000';
  END IF;
END
$preflight$;

-- ---------------------------------------------------------------------------
-- 1. Additive column, composite FK and structural duplicate rule
-- ---------------------------------------------------------------------------
ALTER TABLE public.matriculas ADD COLUMN ano_letivo_id uuid;
ALTER TABLE public.matriculas ADD CONSTRAINT matriculas_ano_letivo_tenant_fk_sc009
  FOREIGN KEY (ano_letivo_id, tenant_id) REFERENCES public.anos_letivos(id, tenant_id) ON DELETE NO ACTION;
CREATE INDEX matriculas_ano_letivo_tenant_sc009 ON public.matriculas(ano_letivo_id, tenant_id);
-- One ACTIVE enrollment per student, course and school year (a student cannot sit in
-- two classes of the same course in the same year). Inactive history is not counted.
CREATE UNIQUE INDEX matriculas_ativa_aluno_curso_ano_key_sc009
  ON public.matriculas(tenant_id, usuario_id, curso_id, ano_letivo_id)
  WHERE situacao = 'ativa' AND ano_letivo_id IS NOT NULL;
CREATE INDEX matriculas_turma_ativa_sc009 ON public.matriculas(turma_id) WHERE situacao = 'ativa';

-- ---------------------------------------------------------------------------
-- 2. Integrity trigger (deterministic, independent of RLS visibility)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sc009_guard_matricula()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_turma public.turmas%ROWTYPE;
  v_ano public.anos_letivos%ROWTYPE;
  v_ocupadas integer;
  v_entra boolean;
BEGIN
  -- An application session may only write its own school (checked before any lookup).
  IF auth.uid() IS NOT NULL AND NEW.tenant_id IS DISTINCT FROM public.current_tenant_id() THEN
    RAISE EXCEPTION 'escrita fora da escola da sessao' USING ERRCODE = '42501';
  END IF;

  IF NEW.turma_id IS NULL THEN
    NEW.ano_letivo_id := NULL;           -- legacy / course-only enrollment: unchanged rules
    RETURN NEW;
  END IF;

  -- Serialises every write that may take a seat of this class.
  SELECT * INTO v_turma FROM public.turmas t WHERE t.id = NEW.turma_id FOR UPDATE;
  IF NOT FOUND OR v_turma.tenant_id IS DISTINCT FROM NEW.tenant_id THEN
    RAISE EXCEPTION 'turma nao encontrada nesta escola' USING ERRCODE = '23514';
  END IF;
  -- The year is always the class's year: never taken from the client.
  NEW.ano_letivo_id := v_turma.ano_letivo_id;

  v_entra := NEW.situacao = 'ativa' AND (
    TG_OP = 'INSERT'
    OR NEW.turma_id IS DISTINCT FROM OLD.turma_id
    OR OLD.situacao IS DISTINCT FROM 'ativa');

  -- Year-linked (SC-005) classes: an active enrollment always belongs to an active
  -- student of this school, also when an existing row is re-pointed to another person.
  IF NEW.situacao = 'ativa' AND v_turma.ano_letivo_id IS NOT NULL
     AND (v_entra OR NEW.usuario_id IS DISTINCT FROM OLD.usuario_id)
     AND NOT EXISTS (
       SELECT 1 FROM public.usuarios u
       WHERE u.id = NEW.usuario_id AND u.tenant_id = NEW.tenant_id AND u.perfil = 'aluno' AND u.ativo IS TRUE
     ) THEN
    RAISE EXCEPTION 'estudante nao encontrado ou inativo nesta escola' USING ERRCODE = '23514';
  END IF;

  IF v_entra AND v_turma.ano_letivo_id IS NOT NULL THEN
    -- Year-linked (SC-005) classes: official academic rules.
    IF v_turma.ativa IS NOT TRUE THEN
      RAISE EXCEPTION 'turma inativa nao aceita matricula' USING ERRCODE = '23514';
    END IF;
    SELECT * INTO v_ano FROM public.anos_letivos a WHERE a.id = v_turma.ano_letivo_id;
    IF v_ano.situacao = 'encerrado' THEN
      RAISE EXCEPTION 'ano letivo encerrado nao aceita matricula' USING ERRCODE = '23514';
    END IF;
  END IF;

  IF v_entra AND v_turma.max_alunos IS NOT NULL THEN
    IF pg_catalog.current_setting('transaction_isolation') = 'repeatable read' THEN
      RAISE EXCEPTION 'matricula em turma com vagas exige isolamento read committed ou serializable'
        USING ERRCODE = '25001';
    END IF;
    SELECT count(*) INTO v_ocupadas FROM public.matriculas m
    WHERE m.turma_id = NEW.turma_id AND m.situacao = 'ativa' AND m.id <> NEW.id;
    IF v_ocupadas >= v_turma.max_alunos THEN
      RAISE EXCEPTION 'turma sem vagas disponiveis' USING ERRCODE = '23514';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_sc009_matricula_guard
  BEFORE INSERT OR UPDATE OF turma_id, situacao, ano_letivo_id, tenant_id, usuario_id ON public.matriculas
  FOR EACH ROW EXECUTE FUNCTION public.sc009_guard_matricula();

REVOKE EXECUTE ON FUNCTION public.sc009_guard_matricula() FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 3. Official RPCs (SECURITY INVOKER: existing RLS is the authority)
-- ---------------------------------------------------------------------------
-- Creates a student (perfil 'aluno', no login yet) and issues the existing 039
-- single-use 24 h invite. The token is returned once, to the management.
CREATE OR REPLACE FUNCTION public.cadastrar_estudante(
  p_nome text, p_email text, p_cpf text DEFAULT NULL, p_telefone text DEFAULT NULL,
  p_unidade_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_tenant uuid;
  v_nome text := regexp_replace(btrim(coalesce(p_nome, '')), '\s+', ' ', 'g');
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_cpf text := nullif(regexp_replace(coalesce(p_cpf, ''), '[^0-9]', '', 'g'), '');
  v_telefone text := nullif(regexp_replace(btrim(coalesce(p_telefone, '')), '\s+', ' ', 'g'), '');
  v_id uuid;
  v_token text;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'gestao ativa da escola requerida' USING ERRCODE = '42501';
  END IF;
  v_tenant := public.current_tenant_id();
  IF length(v_nome) NOT BETWEEN 1 AND 120 THEN
    RAISE EXCEPTION 'nome do estudante invalido' USING ERRCODE = '22023';
  END IF;
  IF v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR length(v_email) > 254 THEN
    RAISE EXCEPTION 'email do estudante invalido' USING ERRCODE = '22023';
  END IF;
  IF v_cpf IS NOT NULL AND length(v_cpf) <> 11 THEN
    RAISE EXCEPTION 'cpf do estudante invalido' USING ERRCODE = '22023';
  END IF;
  IF v_telefone IS NOT NULL AND length(v_telefone) NOT BETWEEN 8 AND 20 THEN
    RAISE EXCEPTION 'telefone do estudante invalido' USING ERRCODE = '22023';
  END IF;
  IF p_unidade_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.unidades u WHERE u.id = p_unidade_id AND u.tenant_id = v_tenant AND u.ativo IS TRUE
  ) THEN
    RAISE EXCEPTION 'unidade nao encontrada ou inativa nesta escola' USING ERRCODE = '23514';
  END IF;
  IF v_cpf IS NOT NULL THEN
    -- Serialises same-CPF registrations in this school (legacy data may already hold
    -- duplicates, so this is a check under lock, not a retroactive unique index).
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('kora.sc009.cpf:' || v_tenant::text || ':' || v_cpf, 0));
    IF EXISTS (SELECT 1 FROM public.usuarios u WHERE u.tenant_id = v_tenant AND u.perfil = 'aluno' AND u.cpf = v_cpf) THEN
      RAISE EXCEPTION 'ja existe estudante com este cpf nesta escola' USING ERRCODE = '23505';
    END IF;
  END IF;
  BEGIN
    INSERT INTO public.usuarios(tenant_id, unidade_id, perfil, nome, email, cpf, telefone, ativo)
    VALUES (v_tenant, p_unidade_id, 'aluno', v_nome, v_email, v_cpf, v_telefone, true)
    RETURNING id INTO v_id;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'ja existe usuario com este email nesta escola' USING ERRCODE = '23505';
  END;
  v_token := public.criar_convite_vinculo(v_id);
  RETURN jsonb_build_object('aluno_id', v_id, 'convite', v_token);
END
$$;

-- Official enrollment. Class, course, unit and school year come from the class row;
-- the integrity trigger re-checks state, capacity (under lock) and the session school.
CREATE OR REPLACE FUNCTION public.matricular_estudante(p_aluno_id uuid, p_turma_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_tenant uuid;
  v_turma public.turmas%ROWTYPE;
  v_situacao_ano text;
  v_id uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'gestao ativa da escola requerida' USING ERRCODE = '42501';
  END IF;
  v_tenant := public.current_tenant_id();
  IF NOT EXISTS (
    SELECT 1 FROM public.usuarios u
    WHERE u.id = p_aluno_id AND u.tenant_id = v_tenant AND u.perfil = 'aluno' AND u.ativo IS TRUE
  ) THEN
    RAISE EXCEPTION 'estudante nao encontrado ou inativo nesta escola' USING ERRCODE = '23514';
  END IF;
  SELECT * INTO v_turma FROM public.turmas t WHERE t.id = p_turma_id AND t.tenant_id = v_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'turma nao encontrada nesta escola' USING ERRCODE = '23514';
  END IF;
  IF v_turma.ano_letivo_id IS NULL THEN
    RAISE EXCEPTION 'turma sem ano letivo: matricula oficial exige turma do SC-005' USING ERRCODE = '23514';
  END IF;
  IF v_turma.ativa IS NOT TRUE THEN
    RAISE EXCEPTION 'turma inativa nao aceita matricula' USING ERRCODE = '23514';
  END IF;
  SELECT a.situacao INTO v_situacao_ano FROM public.anos_letivos a
  WHERE a.id = v_turma.ano_letivo_id AND a.tenant_id = v_tenant;
  IF v_situacao_ano IS NULL OR v_situacao_ano = 'encerrado' THEN
    RAISE EXCEPTION 'ano letivo encerrado nao aceita matricula' USING ERRCODE = '23514';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.cursos c WHERE c.id = v_turma.curso_id AND c.tenant_id = v_tenant AND c.ativo IS TRUE
  ) THEN
    RAISE EXCEPTION 'curso nao encontrado ou inativo nesta escola' USING ERRCODE = '23514';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.matriculas m
    WHERE m.usuario_id = p_aluno_id AND m.curso_id = v_turma.curso_id AND m.turma_id = p_turma_id
  ) THEN
    RAISE EXCEPTION 'estudante ja possui matricula nesta turma' USING ERRCODE = '23505';
  END IF;
  BEGIN
    INSERT INTO public.matriculas(tenant_id, usuario_id, curso_id, turma_id, unidade_id, situacao, origem, data_matricula)
    VALUES (v_tenant, p_aluno_id, v_turma.curso_id, p_turma_id, v_turma.unidade_id, 'ativa', 'manual', current_date)
    RETURNING id INTO v_id;
  EXCEPTION WHEN unique_violation THEN
    -- Structural backstops: (usuario_id, curso_id, turma_id) of 001 and the active
    -- (student, course, year) index of 055. Both are safe under concurrency.
    IF EXISTS (
      SELECT 1 FROM public.matriculas m
      WHERE m.usuario_id = p_aluno_id AND m.curso_id = v_turma.curso_id AND m.turma_id = p_turma_id
    ) THEN
      RAISE EXCEPTION 'estudante ja possui matricula nesta turma' USING ERRCODE = '23505';
    END IF;
    RAISE EXCEPTION 'estudante ja possui matricula ativa neste curso e ano letivo' USING ERRCODE = '23505';
  END;
  RETURN v_id;
END
$$;

REVOKE ALL ON FUNCTION public.cadastrar_estudante(text, text, text, text, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.matricular_estudante(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cadastrar_estudante(text, text, text, text, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.matricular_estudante(uuid, uuid) TO authenticated;

-- ---------------------------------------------------------------------------
-- 4. Postconditions (any violation aborts and rolls back the migration)
-- ---------------------------------------------------------------------------
DO $postconditions$
DECLARE
  v_open text;
BEGIN
  -- P1: RPCs are SECURITY INVOKER, not executable by anon/PUBLIC, executable by authenticated.
  SELECT string_agg(f::text, ', ') INTO v_open
  FROM unnest(ARRAY[
    'public.cadastrar_estudante(text,text,text,text,uuid)'::regprocedure,
    'public.matricular_estudante(uuid,uuid)'::regprocedure]) AS f
  WHERE (SELECT prosecdef FROM pg_catalog.pg_proc WHERE oid = f)
     OR pg_catalog.has_function_privilege('anon', f, 'EXECUTE')
     OR NOT pg_catalog.has_function_privilege('authenticated', f, 'EXECUTE')
     OR EXISTS (SELECT 1 FROM pg_catalog.pg_proc p CROSS JOIN LATERAL pg_catalog.aclexplode(coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))) x
                WHERE p.oid = f AND x.grantee = 0);
  IF v_open IS NOT NULL THEN
    RAISE EXCEPTION 'KORA 055 POSTCONDITION: RPC security/ACL mismatch: %', v_open USING ERRCODE = '42501';
  END IF;

  -- P2: the integrity trigger function is not executable by any application role.
  SELECT string_agg(r, ', ') INTO v_open
  FROM unnest(ARRAY['anon', 'authenticated', 'service_role']) AS r
  WHERE to_regrole(r) IS NOT NULL
    AND pg_catalog.has_function_privilege(r, 'public.sc009_guard_matricula()'::regprocedure, 'EXECUTE');
  IF v_open IS NOT NULL THEN
    RAISE EXCEPTION 'KORA 055 POSTCONDITION: trigger function executable: %', v_open USING ERRCODE = '42501';
  END IF;

  -- P3: legacy enrollments were not backfilled; existing policies untouched.
  IF EXISTS (SELECT 1 FROM public.matriculas WHERE ano_letivo_id IS NOT NULL) THEN
    RAISE EXCEPTION 'KORA 055 POSTCONDITION: legacy enrollments were linked to a year' USING ERRCODE = '23514';
  END IF;
  IF (SELECT count(*) FROM pg_catalog.pg_policy WHERE polrelid = 'public.matriculas'::regclass) <> 3 THEN
    RAISE EXCEPTION 'KORA 055 POSTCONDITION: matriculas policies changed' USING ERRCODE = '42501';
  END IF;
END
$postconditions$;

COMMIT;
