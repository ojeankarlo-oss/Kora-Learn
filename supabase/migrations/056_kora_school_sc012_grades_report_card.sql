-- KORA LEARN — Migration 056: SC-012 (notas, médias e boletim) — PKG-3
-- Forward-only and additive. Historical migrations 001–055 are untouched.
--
-- Approved pedagogical rules (MVP):
--   grades 0–10; simple arithmetic mean per subject and period; results rounded to
--   2 decimals; passing mean 6.0 and minimum attendance 75 % by default, configurable
--   per school year/offering while the year is in planejamento and frozen afterwards;
--   no automated recovery; no official approval/failure while anything is pending;
--   a missing grade is NEVER read as zero.
--
-- Scope (and nothing else):
--   1. anos_letivos: nota_minima_aprovacao, frequencia_minima, exige_frequencia
--      (+ freeze trigger, RPC configurar_regras_avaliacao).
--   2. public.notas — one row per (official enrollment, subject, period, instrument).
--      Written only by the teacher holding the ACTIVE canonical SC-004 assignment for
--      the class+subject (RLS + guard trigger), only while the year is em_andamento and
--      the period is open. Explicit, audited import of an SC-011 attempt
--      (importar_nota_avaliacao): never automatic.
--   3. public.fechamentos_periodo — management closes a period (in order, append-only).
--   4. public.notas_correcoes — append-only audit of every change to a closed grade;
--      only management, with mandatory justification (corrigir_nota_fechada).
--   5. Read RPCs: periodos_da_turma (teacher/management) and boletim_matricula
--      (management, the student himself, an eligible linked guardian).
--
-- Attendance is read from the existing registros_aula/presencas (SC-004/SC-010 data):
-- per period, the class+subject lessons dated inside the period and the student's
-- presence rows. 'ausente' is an absence; 'presente' and 'justificada' are not; a lesson
-- without a presence row for the student is not counted (missing data is not zero).
--
-- Not touched: policies/grants of existing tables, SC-004 assignments, SC-005/SC-008/
-- SC-009 objects (only additive columns on anos_letivos), Payments.

-- One transaction: a failed preflight or postcondition leaves nothing behind.
BEGIN;

-- ---------------------------------------------------------------------------
-- 0. Preflight (fail closed)
-- ---------------------------------------------------------------------------
DO $preflight$
BEGIN
  IF to_regclass('public.anos_letivos') IS NULL OR to_regclass('public.periodos_letivos') IS NULL
     OR to_regclass('public.matriculas') IS NULL OR to_regclass('public.atribuicoes_academicas_professor') IS NULL
     OR to_regclass('public.registros_aula') IS NULL OR to_regclass('public.presencas') IS NULL
     OR to_regclass('public.avaliacao_tentativas') IS NULL
     OR to_regprocedure('public.teacher_has_assignment(uuid,uuid)') IS NULL
     OR to_regprocedure('public.responsavel_vinculado(uuid)') IS NULL
     OR to_regprocedure('public.matricular_estudante(uuid,uuid)') IS NULL THEN
    RAISE EXCEPTION 'KORA 056: prerequisite schema (042/053/054/055) is incomplete' USING ERRCODE = '3F000';
  END IF;
  IF to_regclass('public.notas') IS NOT NULL OR to_regclass('public.fechamentos_periodo') IS NOT NULL
     OR to_regclass('public.notas_correcoes') IS NOT NULL
     OR EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public'
                AND table_name = 'anos_letivos' AND column_name = 'nota_minima_aprovacao') THEN
    RAISE EXCEPTION 'KORA 056: SC-012 objects already exist' USING ERRCODE = '42P07';
  END IF;
  IF to_regclass('public.periodos_letivos_id_tenant_key_sc005') IS NULL
     OR to_regclass('public.matriculas_id_tenant_key_sc003') IS NULL
     OR to_regclass('public.avaliacao_tentativas_id_tenant_key_sc003') IS NULL THEN
    RAISE EXCEPTION 'KORA 056: tenant keys of 040/053 are missing' USING ERRCODE = '3F000';
  END IF;
END
$preflight$;

-- ---------------------------------------------------------------------------
-- 1. Evaluation rules per school year (= per school and offering)
-- ---------------------------------------------------------------------------
ALTER TABLE public.anos_letivos
  ADD COLUMN nota_minima_aprovacao numeric(4,2) NOT NULL DEFAULT 6.00,
  ADD COLUMN frequencia_minima numeric(5,2) NOT NULL DEFAULT 75.00,
  ADD COLUMN exige_frequencia boolean NOT NULL DEFAULT true,
  ADD CONSTRAINT anos_letivos_nota_minima_ck_sc012 CHECK (nota_minima_aprovacao BETWEEN 0 AND 10),
  ADD CONSTRAINT anos_letivos_frequencia_minima_ck_sc012 CHECK (frequencia_minima BETWEEN 0 AND 100);

CREATE OR REPLACE FUNCTION public.sc012_guard_regras_ano()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF (NEW.nota_minima_aprovacao IS DISTINCT FROM OLD.nota_minima_aprovacao
      OR NEW.frequencia_minima IS DISTINCT FROM OLD.frequencia_minima
      OR NEW.exige_frequencia IS DISTINCT FROM OLD.exige_frequencia)
     AND OLD.situacao <> 'planejamento' THEN
    RAISE EXCEPTION 'regras de avaliacao congeladas apos o inicio do ano letivo' USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END
$$;
CREATE TRIGGER trg_sc012_regras_ano_guard
  BEFORE UPDATE OF nota_minima_aprovacao, frequencia_minima, exige_frequencia ON public.anos_letivos
  FOR EACH ROW EXECUTE FUNCTION public.sc012_guard_regras_ano();
GRANT UPDATE (nota_minima_aprovacao, frequencia_minima, exige_frequencia) ON TABLE public.anos_letivos TO authenticated;

-- ---------------------------------------------------------------------------
-- 2. Tables
-- ---------------------------------------------------------------------------
CREATE TABLE public.notas (
  id                     uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id              uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  matricula_id           uuid NOT NULL,
  aluno_id               uuid NOT NULL,
  turma_id               uuid NOT NULL,
  ano_letivo_id          uuid NOT NULL,
  disciplina_id          uuid NOT NULL,
  periodo_letivo_id      uuid NOT NULL,
  instrumento            text NOT NULL,
  nota                   numeric(4,2) NOT NULL,
  origem                 text NOT NULL DEFAULT 'manual',
  avaliacao_tentativa_id uuid,
  lancado_por            uuid,
  atualizado_por         uuid,
  created_at             timestamptz NOT NULL DEFAULT now(),
  updated_at             timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT notas_valor_ck CHECK (nota BETWEEN 0 AND 10),
  CONSTRAINT notas_instrumento_ck CHECK (length(btrim(instrumento)) BETWEEN 1 AND 60),
  CONSTRAINT notas_origem_ck CHECK (origem IN ('manual', 'avaliacao_online')
    AND ((origem = 'avaliacao_online') = (avaliacao_tentativa_id IS NOT NULL))),
  CONSTRAINT notas_matricula_tenant_fk_sc012 FOREIGN KEY (matricula_id, tenant_id) REFERENCES public.matriculas(id, tenant_id) ON DELETE NO ACTION,
  CONSTRAINT notas_aluno_tenant_fk_sc012 FOREIGN KEY (aluno_id, tenant_id) REFERENCES public.usuarios(id, tenant_id) ON DELETE NO ACTION,
  CONSTRAINT notas_turma_tenant_fk_sc012 FOREIGN KEY (turma_id, tenant_id) REFERENCES public.turmas(id, tenant_id) ON DELETE NO ACTION,
  CONSTRAINT notas_ano_tenant_fk_sc012 FOREIGN KEY (ano_letivo_id, tenant_id) REFERENCES public.anos_letivos(id, tenant_id) ON DELETE NO ACTION,
  CONSTRAINT notas_disciplina_tenant_fk_sc012 FOREIGN KEY (disciplina_id, tenant_id) REFERENCES public.disciplinas(id, tenant_id) ON DELETE NO ACTION,
  CONSTRAINT notas_periodo_tenant_fk_sc012 FOREIGN KEY (periodo_letivo_id, tenant_id) REFERENCES public.periodos_letivos(id, tenant_id) ON DELETE NO ACTION,
  CONSTRAINT notas_tentativa_tenant_fk_sc012 FOREIGN KEY (avaliacao_tentativa_id, tenant_id) REFERENCES public.avaliacao_tentativas(id, tenant_id) ON DELETE NO ACTION,
  CONSTRAINT notas_lancador_tenant_fk_sc012 FOREIGN KEY (lancado_por, tenant_id) REFERENCES public.usuarios(id, tenant_id) ON DELETE SET NULL (lancado_por),
  CONSTRAINT notas_atualizador_tenant_fk_sc012 FOREIGN KEY (atualizado_por, tenant_id) REFERENCES public.usuarios(id, tenant_id) ON DELETE SET NULL (atualizado_por)
);
CREATE UNIQUE INDEX notas_id_tenant_key_sc012 ON public.notas(id, tenant_id);
CREATE UNIQUE INDEX notas_matricula_disciplina_periodo_instrumento_key_sc012
  ON public.notas(matricula_id, disciplina_id, periodo_letivo_id, lower(instrumento));
CREATE UNIQUE INDEX notas_tentativa_key_sc012 ON public.notas(avaliacao_tentativa_id) WHERE avaliacao_tentativa_id IS NOT NULL;
CREATE INDEX notas_turma_disciplina_periodo_sc012 ON public.notas(turma_id, disciplina_id, periodo_letivo_id);
CREATE INDEX notas_aluno_sc012 ON public.notas(aluno_id);

CREATE TABLE public.fechamentos_periodo (
  periodo_letivo_id uuid PRIMARY KEY,
  tenant_id         uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  ano_letivo_id     uuid NOT NULL,
  fechado_por       uuid,
  fechado_em        timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT fechamentos_periodo_tenant_fk_sc012 FOREIGN KEY (periodo_letivo_id, tenant_id) REFERENCES public.periodos_letivos(id, tenant_id) ON DELETE NO ACTION,
  CONSTRAINT fechamentos_ano_tenant_fk_sc012 FOREIGN KEY (ano_letivo_id, tenant_id) REFERENCES public.anos_letivos(id, tenant_id) ON DELETE NO ACTION,
  CONSTRAINT fechamentos_autor_tenant_fk_sc012 FOREIGN KEY (fechado_por, tenant_id) REFERENCES public.usuarios(id, tenant_id) ON DELETE SET NULL (fechado_por)
);

CREATE TABLE public.notas_correcoes (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  nota_id         uuid NOT NULL,
  valor_anterior  numeric(4,2) NOT NULL,
  valor_novo      numeric(4,2) NOT NULL,
  justificativa   text NOT NULL,
  corrigido_por   uuid NOT NULL,
  corrigido_em    timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT notas_correcoes_justificativa_ck CHECK (length(btrim(justificativa)) BETWEEN 15 AND 1000),
  CONSTRAINT notas_correcoes_nota_tenant_fk_sc012 FOREIGN KEY (nota_id, tenant_id) REFERENCES public.notas(id, tenant_id) ON DELETE NO ACTION,
  CONSTRAINT notas_correcoes_autor_tenant_fk_sc012 FOREIGN KEY (corrigido_por, tenant_id) REFERENCES public.usuarios(id, tenant_id) ON DELETE NO ACTION
);
CREATE INDEX notas_correcoes_nota_sc012 ON public.notas_correcoes(nota_id);

-- ---------------------------------------------------------------------------
-- 3. Integrity triggers (deterministic, independent of RLS visibility)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sc012_guard_nota()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_m public.matriculas%ROWTYPE;
  v_ano public.anos_letivos%ROWTYPE;
  v_correcao boolean := false;
  v_fechado boolean;
  v_t public.avaliacao_tentativas%ROWTYPE;
  v_av public.avaliacoes%ROWTYPE;
  v_professor boolean := false;
BEGIN
  IF auth.uid() IS NOT NULL THEN
    IF NEW.tenant_id IS DISTINCT FROM public.current_tenant_id() THEN
      RAISE EXCEPTION 'escrita fora da escola da sessao' USING ERRCODE = '42501';
    END IF;
    v_professor := public.current_perfil() = 'professor';
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF NEW.id IS DISTINCT FROM OLD.id OR NEW.tenant_id IS DISTINCT FROM OLD.tenant_id
       OR NEW.matricula_id IS DISTINCT FROM OLD.matricula_id OR NEW.disciplina_id IS DISTINCT FROM OLD.disciplina_id
       OR NEW.periodo_letivo_id IS DISTINCT FROM OLD.periodo_letivo_id
       OR lower(NEW.instrumento) IS DISTINCT FROM lower(OLD.instrumento)
       OR NEW.origem IS DISTINCT FROM OLD.origem
       OR NEW.avaliacao_tentativa_id IS DISTINCT FROM OLD.avaliacao_tentativa_id
       OR NEW.lancado_por IS DISTINCT FROM OLD.lancado_por OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
      RAISE EXCEPTION 'campos estruturais da nota sao imutaveis' USING ERRCODE = '42501';
    END IF;
    -- The only path for a closed or imported grade: an audit row of THIS transaction
    -- (notas_correcoes is writable only by the management RPC corrigir_nota_fechada).
    v_correcao := EXISTS (
      SELECT 1 FROM public.notas_correcoes c
      WHERE c.nota_id = OLD.id AND c.corrigido_em = now()
        AND c.valor_anterior = OLD.nota AND c.valor_novo = NEW.nota);
  END IF;

  -- Everything structural is derived from the official enrollment.
  SELECT * INTO v_m FROM public.matriculas m WHERE m.id = NEW.matricula_id FOR SHARE;
  IF NOT FOUND OR v_m.tenant_id IS DISTINCT FROM NEW.tenant_id OR v_m.ano_letivo_id IS NULL OR v_m.turma_id IS NULL THEN
    IF v_professor THEN
      RAISE EXCEPTION 'professor sem atribuicao ativa nesta turma e disciplina' USING ERRCODE = '42501';
    END IF;
    RAISE EXCEPTION 'nota exige matricula oficial desta escola' USING ERRCODE = '23514';
  END IF;
  NEW.aluno_id := v_m.usuario_id;
  NEW.turma_id := v_m.turma_id;
  NEW.ano_letivo_id := v_m.ano_letivo_id;

  -- Canonical SC-004 authority, re-checked here (also after a revocation).
  IF v_professor AND NOT public.teacher_has_assignment(NEW.turma_id, NEW.disciplina_id) THEN
    RAISE EXCEPTION 'professor sem atribuicao ativa nesta turma e disciplina' USING ERRCODE = '42501';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.disciplinas d
                 WHERE d.id = NEW.disciplina_id AND d.tenant_id = NEW.tenant_id AND d.curso_id = v_m.curso_id) THEN
    RAISE EXCEPTION 'disciplina fora do curso da matricula' USING ERRCODE = '23514';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.periodos_letivos p
                 WHERE p.id = NEW.periodo_letivo_id AND p.tenant_id = NEW.tenant_id AND p.ano_letivo_id = v_m.ano_letivo_id) THEN
    RAISE EXCEPTION 'periodo fora do ano letivo da matricula' USING ERRCODE = '23514';
  END IF;

  IF NOT v_correcao THEN
    SELECT * INTO v_ano FROM public.anos_letivos a WHERE a.id = v_m.ano_letivo_id;
    IF v_ano.situacao <> 'em_andamento' THEN
      RAISE EXCEPTION 'notas so podem ser lancadas com o ano letivo em andamento' USING ERRCODE = '23514';
    END IF;
    SELECT EXISTS (SELECT 1 FROM public.fechamentos_periodo f WHERE f.periodo_letivo_id = NEW.periodo_letivo_id) INTO v_fechado;
    IF v_fechado THEN
      RAISE EXCEPTION 'periodo fechado: correcao somente pela gestao com justificativa' USING ERRCODE = '23514';
    END IF;
    IF v_m.situacao <> 'ativa' THEN
      RAISE EXCEPTION 'matricula nao esta ativa' USING ERRCODE = '23514';
    END IF;
    IF TG_OP = 'UPDATE' AND OLD.avaliacao_tentativa_id IS NOT NULL AND NEW.nota IS DISTINCT FROM OLD.nota THEN
      RAISE EXCEPTION 'nota importada da avaliacao online nao pode ser alterada' USING ERRCODE = '23514';
    END IF;
  END IF;

  -- Explicit SC-011 import: same student/enrollment, assessment of this class and
  -- subject, fully graded attempt, value = attempt percentage converted to 0–10.
  IF NEW.avaliacao_tentativa_id IS NOT NULL AND TG_OP = 'INSERT' THEN
    SELECT * INTO v_t FROM public.avaliacao_tentativas t WHERE t.id = NEW.avaliacao_tentativa_id;
    SELECT * INTO v_av FROM public.avaliacoes a WHERE a.id = v_t.avaliacao_id;
    IF v_t.id IS NULL OR v_t.tenant_id IS DISTINCT FROM NEW.tenant_id OR v_t.matricula_id IS DISTINCT FROM NEW.matricula_id
       OR v_t.usuario_id IS DISTINCT FROM NEW.aluno_id OR v_av.turma_id IS DISTINCT FROM NEW.turma_id
       OR v_av.disciplina_id IS DISTINCT FROM NEW.disciplina_id
       OR v_t.percentual IS NULL OR v_t.aprovada IS NULL THEN
      RAISE EXCEPTION 'tentativa incompativel ou sem correcao concluida' USING ERRCODE = '23514';
    END IF;
    IF NEW.nota IS DISTINCT FROM round(v_t.percentual / 10.0, 2) THEN
      RAISE EXCEPTION 'nota importada difere do resultado da tentativa' USING ERRCODE = '23514';
    END IF;
  END IF;

  IF TG_OP = 'INSERT' THEN
    NEW.instrumento := regexp_replace(btrim(NEW.instrumento), '\s+', ' ', 'g');
    NEW.lancado_por := public.current_usuario_id();
    NEW.atualizado_por := NULL;
    NEW.created_at := now();
  ELSE
    NEW.atualizado_por := public.current_usuario_id();
  END IF;
  NEW.updated_at := now();
  RETURN NEW;
END
$$;

CREATE OR REPLACE FUNCTION public.sc012_guard_fechamento()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_p public.periodos_letivos%ROWTYPE;
  v_situacao text;
BEGIN
  IF auth.uid() IS NOT NULL AND NEW.tenant_id IS DISTINCT FROM public.current_tenant_id() THEN
    RAISE EXCEPTION 'escrita fora da escola da sessao' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_p FROM public.periodos_letivos p WHERE p.id = NEW.periodo_letivo_id;
  IF NOT FOUND OR v_p.tenant_id IS DISTINCT FROM NEW.tenant_id THEN
    RAISE EXCEPTION 'periodo letivo nao encontrado nesta escola' USING ERRCODE = '23514';
  END IF;
  -- Serialises closings of one school year.
  SELECT a.situacao INTO v_situacao FROM public.anos_letivos a WHERE a.id = v_p.ano_letivo_id FOR UPDATE;
  IF v_situacao <> 'em_andamento' THEN
    RAISE EXCEPTION 'periodo so pode ser fechado com o ano letivo em andamento' USING ERRCODE = '23514';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.periodos_letivos p
    WHERE p.ano_letivo_id = v_p.ano_letivo_id AND p.ordem < v_p.ordem
      AND NOT EXISTS (SELECT 1 FROM public.fechamentos_periodo f WHERE f.periodo_letivo_id = p.id)
  ) THEN
    RAISE EXCEPTION 'feche antes os periodos anteriores' USING ERRCODE = '23514';
  END IF;
  NEW.ano_letivo_id := v_p.ano_letivo_id;
  NEW.fechado_por := public.current_usuario_id();
  NEW.fechado_em := now();
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_sc012_nota_guard
  BEFORE INSERT OR UPDATE ON public.notas
  FOR EACH ROW EXECUTE FUNCTION public.sc012_guard_nota();
CREATE TRIGGER trg_sc012_fechamento_guard
  BEFORE INSERT ON public.fechamentos_periodo
  FOR EACH ROW EXECUTE FUNCTION public.sc012_guard_fechamento();

REVOKE EXECUTE ON FUNCTION public.sc012_guard_regras_ano() FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.sc012_guard_nota() FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.sc012_guard_fechamento() FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4. RLS and least-privilege ACL
-- ---------------------------------------------------------------------------
ALTER TABLE public.notas ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fechamentos_periodo ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.notas_correcoes ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.notas, public.fechamentos_periodo, public.notas_correcoes FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT ON TABLE public.notas TO authenticated;
GRANT UPDATE (nota) ON TABLE public.notas TO authenticated;
GRANT SELECT, INSERT ON TABLE public.fechamentos_periodo TO authenticated;
GRANT SELECT ON TABLE public.notas_correcoes TO authenticated;   -- writes only via corrigir_nota_fechada

-- Grades: management reads the school; the teacher reads/writes only the class and
-- subject of an ACTIVE canonical assignment; the student reads his own; an eligible
-- linked guardian reads the linked student's.
CREATE POLICY notas_staff_select ON public.notas FOR SELECT TO authenticated
  USING (tenant_id = public.current_tenant_id() AND public.is_staff());
CREATE POLICY notas_professor_select ON public.notas FOR SELECT TO authenticated
  USING (tenant_id = public.current_tenant_id() AND public.teacher_has_assignment(turma_id, disciplina_id));
CREATE POLICY notas_professor_insert ON public.notas FOR INSERT TO authenticated
  WITH CHECK (tenant_id = public.current_tenant_id() AND public.teacher_has_assignment(turma_id, disciplina_id));
CREATE POLICY notas_professor_update ON public.notas FOR UPDATE TO authenticated
  USING (tenant_id = public.current_tenant_id() AND public.teacher_has_assignment(turma_id, disciplina_id))
  WITH CHECK (tenant_id = public.current_tenant_id() AND public.teacher_has_assignment(turma_id, disciplina_id));
CREATE POLICY notas_aluno_select ON public.notas FOR SELECT TO authenticated
  USING (tenant_id = public.current_tenant_id() AND aluno_id = public.current_usuario_id()
         AND public.current_perfil() = 'aluno');
CREATE POLICY notas_responsavel_select ON public.notas FOR SELECT TO authenticated
  USING (tenant_id = public.current_tenant_id() AND public.responsavel_vinculado(aluno_id));

CREATE POLICY fechamentos_staff_select ON public.fechamentos_periodo FOR SELECT TO authenticated
  USING (tenant_id = public.current_tenant_id() AND public.is_staff());
CREATE POLICY fechamentos_staff_insert ON public.fechamentos_periodo FOR INSERT TO authenticated
  WITH CHECK (tenant_id = public.current_tenant_id() AND public.is_staff());

CREATE POLICY notas_correcoes_staff_select ON public.notas_correcoes FOR SELECT TO authenticated
  USING (tenant_id = public.current_tenant_id() AND public.is_staff());

-- ---------------------------------------------------------------------------
-- 5. RPCs
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.configurar_regras_avaliacao(
  p_ano_letivo_id uuid, p_nota_minima numeric, p_frequencia_minima numeric, p_exige_frequencia boolean
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'gestao ativa da escola requerida' USING ERRCODE = '42501';
  END IF;
  IF p_nota_minima IS NULL OR p_nota_minima NOT BETWEEN 0 AND 10
     OR p_frequencia_minima IS NULL OR p_frequencia_minima NOT BETWEEN 0 AND 100 OR p_exige_frequencia IS NULL THEN
    RAISE EXCEPTION 'regras de avaliacao invalidas' USING ERRCODE = '22023';
  END IF;
  UPDATE public.anos_letivos
  SET nota_minima_aprovacao = round(p_nota_minima, 2), frequencia_minima = round(p_frequencia_minima, 2),
      exige_frequencia = p_exige_frequencia
  WHERE id = p_ano_letivo_id AND tenant_id = public.current_tenant_id();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ano letivo nao encontrado nesta escola' USING ERRCODE = '23514';
  END IF;
  RETURN true;
END
$$;

-- Teacher launch (insert or update of the same instrument). Authority: RLS + trigger.
CREATE OR REPLACE FUNCTION public.lancar_nota(
  p_matricula_id uuid, p_disciplina_id uuid, p_periodo_letivo_id uuid, p_instrumento text, p_nota numeric
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_instr text := regexp_replace(btrim(coalesce(p_instrumento, '')), '\s+', ' ', 'g');
  v_id uuid;
BEGIN
  IF auth.uid() IS NULL OR public.current_perfil() IS DISTINCT FROM 'professor' THEN
    RAISE EXCEPTION 'professor sem atribuicao ativa nesta turma e disciplina' USING ERRCODE = '42501';
  END IF;
  IF length(v_instr) NOT BETWEEN 1 AND 60 THEN
    RAISE EXCEPTION 'instrumento de avaliacao invalido' USING ERRCODE = '22023';
  END IF;
  IF p_nota IS NULL OR p_nota NOT BETWEEN 0 AND 10 OR p_nota <> round(p_nota, 2) THEN
    RAISE EXCEPTION 'nota deve estar entre 0 e 10 com ate duas casas decimais' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.notas(tenant_id, matricula_id, aluno_id, turma_id, ano_letivo_id, disciplina_id, periodo_letivo_id, instrumento, nota)
  VALUES (public.current_tenant_id(), p_matricula_id, p_matricula_id, p_matricula_id, p_matricula_id,
          p_disciplina_id, p_periodo_letivo_id, v_instr, p_nota)
  ON CONFLICT (matricula_id, disciplina_id, periodo_letivo_id, lower(instrumento))
  DO UPDATE SET nota = EXCLUDED.nota
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

-- Explicit, auditable import of ONE graded SC-011 attempt (never automatic).
CREATE OR REPLACE FUNCTION public.importar_nota_avaliacao(
  p_tentativa_id uuid, p_periodo_letivo_id uuid, p_instrumento text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_instr text := regexp_replace(btrim(coalesce(p_instrumento, '')), '\s+', ' ', 'g');
  v_t record;
  v_id uuid;
BEGIN
  IF auth.uid() IS NULL OR public.current_perfil() IS DISTINCT FROM 'professor' THEN
    RAISE EXCEPTION 'professor sem atribuicao ativa nesta turma e disciplina' USING ERRCODE = '42501';
  END IF;
  IF length(v_instr) NOT BETWEEN 1 AND 60 THEN
    RAISE EXCEPTION 'instrumento de avaliacao invalido' USING ERRCODE = '22023';
  END IF;
  -- Visible only within the teacher's SC-011 assessment scope (existing RLS).
  SELECT t.matricula_id, t.percentual, t.aprovada, a.disciplina_id INTO v_t
  FROM public.avaliacao_tentativas t JOIN public.avaliacoes a ON a.id = t.avaliacao_id
  WHERE t.id = p_tentativa_id;
  IF v_t.matricula_id IS NULL OR v_t.percentual IS NULL OR v_t.aprovada IS NULL THEN
    RAISE EXCEPTION 'tentativa incompativel ou sem correcao concluida' USING ERRCODE = '23514';
  END IF;
  BEGIN
    INSERT INTO public.notas(tenant_id, matricula_id, aluno_id, turma_id, ano_letivo_id, disciplina_id, periodo_letivo_id,
                             instrumento, nota, origem, avaliacao_tentativa_id)
    VALUES (public.current_tenant_id(), v_t.matricula_id, v_t.matricula_id, v_t.matricula_id, v_t.matricula_id,
            v_t.disciplina_id, p_periodo_letivo_id, v_instr, round(v_t.percentual / 10.0, 2), 'avaliacao_online', p_tentativa_id)
    RETURNING id INTO v_id;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'tentativa ja importada ou instrumento ja usado neste periodo' USING ERRCODE = '23505';
  END;
  RETURN v_id;
END
$$;

-- Management closes a period (in order; irreversible; grades freeze).
CREATE OR REPLACE FUNCTION public.fechar_periodo_letivo(p_periodo_letivo_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'gestao ativa da escola requerida' USING ERRCODE = '42501';
  END IF;
  BEGIN
    INSERT INTO public.fechamentos_periodo(periodo_letivo_id, tenant_id, ano_letivo_id)
    VALUES (p_periodo_letivo_id, public.current_tenant_id(), p_periodo_letivo_id);
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'periodo ja fechado' USING ERRCODE = '23505';
  END;
  RETURN true;
END
$$;

-- Justified, audited correction of a grade of a CLOSED period. SECURITY DEFINER is
-- required: the audit table is not writable by any application role, and the guard
-- trigger only accepts a closed-grade change backed by an audit row of the same
-- transaction. Authority is checked explicitly first (management of the session school).
CREATE OR REPLACE FUNCTION public.corrigir_nota_fechada(p_nota_id uuid, p_nova_nota numeric, p_justificativa text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_n public.notas%ROWTYPE;
  v_just text := regexp_replace(btrim(coalesce(p_justificativa, '')), '\s+', ' ', 'g');
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'gestao ativa da escola requerida' USING ERRCODE = '42501';
  END IF;
  IF length(v_just) NOT BETWEEN 15 AND 1000 THEN
    RAISE EXCEPTION 'justificativa obrigatoria (minimo 15 caracteres)' USING ERRCODE = '22023';
  END IF;
  IF p_nova_nota IS NULL OR p_nova_nota NOT BETWEEN 0 AND 10 OR p_nova_nota <> round(p_nova_nota, 2) THEN
    RAISE EXCEPTION 'nota deve estar entre 0 e 10 com ate duas casas decimais' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_n FROM public.notas n WHERE n.id = p_nota_id AND n.tenant_id = public.current_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'nota nao encontrada nesta escola' USING ERRCODE = '23514';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.fechamentos_periodo f WHERE f.periodo_letivo_id = v_n.periodo_letivo_id) THEN
    RAISE EXCEPTION 'periodo aberto: altere pelo lancamento regular' USING ERRCODE = '23514';
  END IF;
  IF p_nova_nota = v_n.nota THEN
    RAISE EXCEPTION 'nova nota igual a nota atual' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.notas_correcoes(tenant_id, nota_id, valor_anterior, valor_novo, justificativa, corrigido_por)
  VALUES (v_n.tenant_id, v_n.id, v_n.nota, p_nova_nota, v_just, public.current_usuario_id());
  UPDATE public.notas SET nota = p_nova_nota WHERE id = v_n.id;
  RETURN true;
END
$$;

-- Periods (+ closed flag) of a class for its assigned teachers and the management.
CREATE OR REPLACE FUNCTION public.periodos_da_turma(p_turma_id uuid)
RETURNS TABLE (id uuid, ordem smallint, nome text, data_inicio date, data_fim date, fechado boolean)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT (
    public.is_staff()
    OR EXISTS (SELECT 1 FROM public.atribuicoes_academicas_professor a
               WHERE a.turma_id = p_turma_id AND a.tenant_id = public.current_tenant_id() AND a.ativo IS TRUE
                 AND public.teacher_has_assignment(a.turma_id, a.disciplina_id))
  ) THEN
    RAISE EXCEPTION 'turma nao disponivel' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT p.id, p.ordem, p.nome, p.data_inicio, p.data_fim,
         EXISTS (SELECT 1 FROM public.fechamentos_periodo f WHERE f.periodo_letivo_id = p.id)
  FROM public.turmas t
  JOIN public.periodos_letivos p ON p.ano_letivo_id = t.ano_letivo_id AND p.tenant_id = t.tenant_id
  WHERE t.id = p_turma_id AND t.tenant_id = public.current_tenant_id()
  ORDER BY p.ordem;
END
$$;

-- Report card of ONE official enrollment. SECURITY DEFINER because the student and
-- the guardian cannot read periods/closings (management-only RLS); authority is
-- explicit and uniform: management of the school, the student himself, or an eligible
-- linked guardian. Missing grades/attendance are never zero; no official failure.
CREATE OR REPLACE FUNCTION public.boletim_matricula(p_matricula_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_m public.matriculas%ROWTYPE;
  v_ano public.anos_letivos%ROWTYPE;
  v_periodos jsonb;
  v_total integer;
  v_fechados integer;
  v_disc jsonb;
  v_resultado text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'boletim nao disponivel' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_m FROM public.matriculas m WHERE m.id = p_matricula_id AND m.tenant_id = public.current_tenant_id();
  IF NOT FOUND OR NOT (
       public.is_staff()
    OR (public.current_perfil() = 'aluno' AND v_m.usuario_id = public.current_usuario_id())
    OR public.responsavel_vinculado(v_m.usuario_id)
  ) THEN
    RAISE EXCEPTION 'boletim nao disponivel' USING ERRCODE = '42501';
  END IF;
  IF v_m.ano_letivo_id IS NULL THEN
    RAISE EXCEPTION 'boletim exige matricula oficial com ano letivo' USING ERRCODE = '23514';
  END IF;
  SELECT * INTO v_ano FROM public.anos_letivos a WHERE a.id = v_m.ano_letivo_id;

  SELECT count(*), count(f.periodo_letivo_id),
         coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'ordem', p.ordem, 'nome', p.nome,
           'data_inicio', p.data_inicio, 'data_fim', p.data_fim, 'fechado', f.periodo_letivo_id IS NOT NULL) ORDER BY p.ordem), '[]'::jsonb)
  INTO v_total, v_fechados, v_periodos
  FROM public.periodos_letivos p
  LEFT JOIN public.fechamentos_periodo f ON f.periodo_letivo_id = p.id
  WHERE p.ano_letivo_id = v_m.ano_letivo_id;

  WITH per AS (
    SELECT p.id, p.ordem, p.data_inicio, p.data_fim,
           EXISTS (SELECT 1 FROM public.fechamentos_periodo f WHERE f.periodo_letivo_id = p.id) AS fechado
    FROM public.periodos_letivos p WHERE p.ano_letivo_id = v_m.ano_letivo_id
  ), dis AS (
    SELECT d.id, d.nome, d.ordem FROM public.disciplinas d
    WHERE d.curso_id = v_m.curso_id AND d.tenant_id = v_m.tenant_id
  ), cel AS (
    SELECT dis.id AS disciplina_id, per.id AS periodo_id, per.ordem, per.fechado,
      (SELECT round(avg(n.nota), 2) FROM public.notas n
        WHERE n.matricula_id = v_m.id AND n.disciplina_id = dis.id AND n.periodo_letivo_id = per.id) AS media,
      (SELECT count(*) FROM public.notas n
        WHERE n.matricula_id = v_m.id AND n.disciplina_id = dis.id AND n.periodo_letivo_id = per.id) AS notas_lancadas,
      (SELECT count(pr.id) FROM public.registros_aula ra
         JOIN public.presencas pr ON pr.registro_aula_id = ra.id AND pr.usuario_id = v_m.usuario_id
        WHERE ra.turma_id = v_m.turma_id AND ra.disciplina_id = dis.id AND ra.tenant_id = v_m.tenant_id
          AND ra.data_aula BETWEEN per.data_inicio AND per.data_fim) AS aulas,
      (SELECT count(pr.id) FROM public.registros_aula ra
         JOIN public.presencas pr ON pr.registro_aula_id = ra.id AND pr.usuario_id = v_m.usuario_id AND pr.situacao = 'ausente'
        WHERE ra.turma_id = v_m.turma_id AND ra.disciplina_id = dis.id AND ra.tenant_id = v_m.tenant_id
          AND ra.data_aula BETWEEN per.data_inicio AND per.data_fim) AS faltas
    FROM dis CROSS JOIN per
  ), agg AS (
    SELECT dis.id, dis.nome, dis.ordem,
      jsonb_agg(jsonb_build_object('periodo_id', cel.periodo_id, 'media', cel.media, 'notas_lancadas', cel.notas_lancadas,
        'aulas_registradas', cel.aulas, 'faltas', cel.faltas,
        'frequencia', CASE WHEN cel.aulas > 0 THEN round(100.0 * (cel.aulas - cel.faltas) / cel.aulas, 2) END)
        ORDER BY cel.ordem) AS periodos,
      bool_and(cel.fechado) AS todos_fechados,
      bool_or(cel.fechado AND cel.media IS NULL) AS fechado_sem_nota,
      CASE WHEN bool_and(cel.fechado) AND NOT bool_or(cel.media IS NULL) THEN round(avg(cel.media), 2) END AS media_final,
      sum(cel.aulas) AS aulas, sum(cel.faltas) AS faltas
    FROM dis JOIN cel ON cel.disciplina_id = dis.id
    GROUP BY dis.id, dis.nome, dis.ordem
  ), sit AS (
    SELECT agg.*,
      CASE WHEN agg.aulas > 0 THEN round(100.0 * (agg.aulas - agg.faltas) / agg.aulas, 2) END AS frequencia_final
    FROM agg
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'disciplina_id', sit.id, 'disciplina', sit.nome, 'periodos', sit.periodos,
      'media_final', sit.media_final, 'frequencia_final', sit.frequencia_final,
      'situacao', CASE
        WHEN NOT coalesce(sit.todos_fechados, false) THEN 'em_curso'
        WHEN sit.fechado_sem_nota OR sit.media_final IS NULL THEN 'pendente'
        WHEN v_ano.exige_frequencia AND sit.frequencia_final IS NULL THEN 'pendente'
        WHEN sit.media_final < v_ano.nota_minima_aprovacao THEN 'abaixo_da_media'
        WHEN v_ano.exige_frequencia AND sit.frequencia_final < v_ano.frequencia_minima THEN 'frequencia_insuficiente'
        ELSE 'aprovado_na_disciplina' END)
      ORDER BY sit.ordem, sit.nome), '[]'::jsonb)
  INTO v_disc FROM sit;

  v_resultado := CASE
    WHEN v_total = 0 OR jsonb_array_length(v_disc) = 0 THEN 'pendente'
    WHEN EXISTS (SELECT 1 FROM jsonb_array_elements(v_disc) e WHERE e->>'situacao' = 'em_curso') THEN 'em_curso'
    WHEN NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_disc) e WHERE e->>'situacao' <> 'aprovado_na_disciplina') THEN 'aprovado'
    ELSE 'pendente_de_analise' END;   -- never an automatic official failure (MVP)

  RETURN jsonb_build_object(
    'matricula_id', v_m.id, 'aluno_id', v_m.usuario_id,
    'aluno', (SELECT u.nome FROM public.usuarios u WHERE u.id = v_m.usuario_id),
    'turma', (SELECT t.nome FROM public.turmas t WHERE t.id = v_m.turma_id),
    'ano_letivo', jsonb_build_object('id', v_ano.id, 'nome', v_ano.nome, 'oferta', v_ano.oferta, 'situacao', v_ano.situacao,
      'nota_minima_aprovacao', v_ano.nota_minima_aprovacao, 'frequencia_minima', v_ano.frequencia_minima,
      'exige_frequencia', v_ano.exige_frequencia),
    'periodos', v_periodos, 'periodos_fechados', v_fechados, 'periodos_total', v_total,
    'disciplinas', v_disc, 'resultado', v_resultado);
END
$$;

REVOKE ALL ON FUNCTION public.configurar_regras_avaliacao(uuid, numeric, numeric, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.lancar_nota(uuid, uuid, uuid, text, numeric) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.importar_nota_avaliacao(uuid, uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fechar_periodo_letivo(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.corrigir_nota_fechada(uuid, numeric, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.periodos_da_turma(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.boletim_matricula(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.configurar_regras_avaliacao(uuid, numeric, numeric, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.lancar_nota(uuid, uuid, uuid, text, numeric) TO authenticated;
GRANT EXECUTE ON FUNCTION public.importar_nota_avaliacao(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fechar_periodo_letivo(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.corrigir_nota_fechada(uuid, numeric, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.periodos_da_turma(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.boletim_matricula(uuid) TO authenticated;

-- ---------------------------------------------------------------------------
-- 6. Postconditions (any violation aborts and rolls back the migration)
-- ---------------------------------------------------------------------------
DO $postconditions$
DECLARE
  v_open text;
BEGIN
  IF EXISTS (SELECT 1 FROM pg_catalog.pg_class c WHERE c.oid IN ('public.notas'::regclass,
       'public.fechamentos_periodo'::regclass, 'public.notas_correcoes'::regclass) AND NOT c.relrowsecurity) THEN
    RAISE EXCEPTION 'KORA 056 POSTCONDITION: RLS disabled' USING ERRCODE = '42501';
  END IF;
  -- P1: anon (and roles anon can reach) has no privilege on the new tables.
  SELECT string_agg(format('%s:%s', rel, priv), ', ') INTO v_open
  FROM unnest(ARRAY['public.notas', 'public.fechamentos_periodo', 'public.notas_correcoes']) AS rel
  CROSS JOIN unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) AS priv
  CROSS JOIN pg_catalog.pg_roles actor
  WHERE (actor.rolname = 'anon' OR pg_catalog.pg_has_role('anon', actor.oid, 'MEMBER'))
    AND (pg_catalog.has_table_privilege(actor.oid, rel, priv)
      OR (priv IN ('SELECT', 'INSERT', 'UPDATE', 'REFERENCES') AND pg_catalog.has_any_column_privilege(actor.oid, rel, priv)));
  IF v_open IS NOT NULL THEN
    RAISE EXCEPTION 'KORA 056 POSTCONDITION: anon privilege open: %', v_open USING ERRCODE = '42501';
  END IF;
  -- P2: authenticated: no DELETE/TRUNCATE/REFERENCES/TRIGGER anywhere, no write on the
  -- audit table, no table-level UPDATE; UPDATE only on notas.nota.
  SELECT string_agg(format('%s:%s', rel, priv), ', ') INTO v_open
  FROM unnest(ARRAY['public.notas', 'public.fechamentos_periodo', 'public.notas_correcoes']) AS rel
  CROSS JOIN unnest(ARRAY['UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) AS priv
  WHERE pg_catalog.has_table_privilege('authenticated', rel, priv);
  IF v_open IS NOT NULL
     OR pg_catalog.has_table_privilege('authenticated', 'public.notas_correcoes', 'INSERT')
     OR pg_catalog.has_any_column_privilege('authenticated', 'public.notas_correcoes', 'INSERT')
     OR pg_catalog.has_any_column_privilege('authenticated', 'public.fechamentos_periodo', 'UPDATE')
     OR (SELECT array_agg(a.attname::text ORDER BY a.attname) FROM pg_catalog.pg_attribute a
         WHERE a.attrelid = 'public.notas'::regclass AND a.attnum > 0 AND NOT a.attisdropped
           AND pg_catalog.has_column_privilege('authenticated', 'public.notas', a.attname, 'UPDATE'))
        IS DISTINCT FROM ARRAY['nota'] THEN
    RAISE EXCEPTION 'KORA 056 POSTCONDITION: authenticated ACL mismatch: %', coalesce(v_open, 'column grant') USING ERRCODE = '42501';
  END IF;
  -- P3: RPCs not executable by anon/PUBLIC; INVOKER except the two documented DEFINERs.
  SELECT string_agg(f::text, ', ') INTO v_open
  FROM unnest(ARRAY[
    'public.configurar_regras_avaliacao(uuid,numeric,numeric,boolean)'::regprocedure,
    'public.lancar_nota(uuid,uuid,uuid,text,numeric)'::regprocedure,
    'public.importar_nota_avaliacao(uuid,uuid,text)'::regprocedure,
    'public.fechar_periodo_letivo(uuid)'::regprocedure,
    'public.corrigir_nota_fechada(uuid,numeric,text)'::regprocedure,
    'public.periodos_da_turma(uuid)'::regprocedure,
    'public.boletim_matricula(uuid)'::regprocedure]) AS f
  WHERE pg_catalog.has_function_privilege('anon', f, 'EXECUTE')
     OR NOT pg_catalog.has_function_privilege('authenticated', f, 'EXECUTE')
     OR EXISTS (SELECT 1 FROM pg_catalog.pg_proc p CROSS JOIN LATERAL pg_catalog.aclexplode(coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))) x
                WHERE p.oid = f AND x.grantee = 0)
     OR (SELECT p.prosecdef <> (p.proname IN ('corrigir_nota_fechada', 'periodos_da_turma', 'boletim_matricula'))
         FROM pg_catalog.pg_proc p WHERE p.oid = f)
     OR (SELECT p.prosecdef AND NOT coalesce(p.proconfig @> ARRAY['search_path=""'], false) FROM pg_catalog.pg_proc p WHERE p.oid = f);
  IF v_open IS NOT NULL THEN
    RAISE EXCEPTION 'KORA 056 POSTCONDITION: RPC security/ACL mismatch: %', v_open USING ERRCODE = '42501';
  END IF;
  -- P4: trigger functions are not executable by application roles.
  SELECT string_agg(format('%s:%s', r, f::text), ', ') INTO v_open
  FROM unnest(ARRAY['public.sc012_guard_regras_ano()'::regprocedure, 'public.sc012_guard_nota()'::regprocedure,
                    'public.sc012_guard_fechamento()'::regprocedure]) AS f
  CROSS JOIN unnest(ARRAY['anon', 'authenticated', 'service_role']) AS r
  WHERE to_regrole(r) IS NOT NULL AND pg_catalog.has_function_privilege(r, f, 'EXECUTE');
  IF v_open IS NOT NULL THEN
    RAISE EXCEPTION 'KORA 056 POSTCONDITION: trigger function executable: %', v_open USING ERRCODE = '42501';
  END IF;
END
$postconditions$;

COMMIT;
