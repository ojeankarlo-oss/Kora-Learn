-- KORA LEARN — Migration 053: SC-005 (ano e períodos letivos) + criação oficial de turmas
-- PR-PILOT-01. Forward-only and additive. Historical migrations 001–052 are untouched.
--
-- Scope (and nothing else):
--   1. public.anos_letivos      — school years per school (tenant) and per offering
--                                 (oferta: regular, eja, tecnico, ...), each with its own
--                                 regime (bimestral, trimestral, semestral or
--                                 personalizado); no universal modality is assumed.
--                                 Different offerings may run simultaneous calendars;
--                                 years of the same offering never overlap.
--   2. public.periodos_letivos  — ordered periods inside a year, with coherent dates.
--   3. public.turmas.ano_letivo_id — nullable, tenant-aware link to the year. Legacy
--                                 classes keep NULL: no retroactive backfill.
--   4. RPCs (SECURITY INVOKER): criar_ano_letivo, criar_periodo_letivo,
--      alterar_situacao_ano_letivo, criar_turma, and the planning-only corrections
--      corrigir_ano_letivo and corrigir_periodo_letivo. Authority comes from RLS + is_staff();
--      tenant identity always comes from the session (current_tenant_id()), never
--      from a client parameter.
--
-- Not touched: SC-004 assignments (create_teacher_assignment stays the only way to
-- give a teacher a class), professores_turmas, avisos_turma (teacher Agenda stays
-- disabled), matriculas, assessments (SC-011), grades (SC-012), guardians (SC-008),
-- Payments, existing policies and grants of existing tables.
--
-- Integrity triggers are SECURITY DEFINER with search_path = '' and EXECUTE revoked
-- from every application role (same model as 051): overlap, ordering and closed-year
-- rules must hold for every writer and must not depend on what RLS lets the writer
-- see. The RPCs themselves are SECURITY INVOKER: they add no privilege.
--
-- History: authenticated has no DELETE on the new tables. Configurable columns can be
-- corrected only while the year is in planejamento (no class may end up outside the
-- year, no period may end up outside the year/regime); an em_andamento year only
-- advances its situacao; an encerrado year is immutable and receives no new periods
-- and no new classes. Foreign keys to a year are ON DELETE NO ACTION.
-- Traceability: there is no generic academic audit trail in the schema (only
-- Payments/API-key audit tables). Minimal protection here: criado_por and
-- atualizado_por (last corrector, set by trigger from the session) plus updated_at.
-- A full append-only correction log is a documented follow-up.

-- One transaction: a failed preflight or postcondition leaves nothing behind.
BEGIN;

-- ---------------------------------------------------------------------------
-- 0. Preflight (fail closed)
-- ---------------------------------------------------------------------------
DO $preflight$
BEGIN
  IF to_regclass('public.tenants') IS NULL OR to_regclass('public.usuarios') IS NULL
     OR to_regclass('public.turmas') IS NULL OR to_regclass('public.cursos') IS NULL
     OR to_regclass('public.unidades') IS NULL
     OR to_regclass('public.atribuicoes_academicas_professor') IS NULL THEN
    RAISE EXCEPTION 'KORA 053: prerequisite school schema is incomplete' USING ERRCODE = '3F000';
  END IF;
  IF to_regclass('public.anos_letivos') IS NOT NULL OR to_regclass('public.periodos_letivos') IS NOT NULL
     OR EXISTS (SELECT 1 FROM information_schema.columns
                WHERE table_schema = 'public' AND table_name = 'turmas' AND column_name = 'ano_letivo_id') THEN
    RAISE EXCEPTION 'KORA 053: SC-005 objects already exist' USING ERRCODE = '42P07';
  END IF;
  -- Composite tenant-aware parents required below (created by 040).
  IF to_regclass('public.usuarios_id_tenant_key_sc003') IS NULL
     OR to_regclass('public.turmas_id_tenant_key_sc003') IS NULL THEN
    RAISE EXCEPTION 'KORA 053: migration 040 tenant keys are missing' USING ERRCODE = '3F000';
  END IF;
END
$preflight$;

-- ---------------------------------------------------------------------------
-- 1. Tables
-- ---------------------------------------------------------------------------
CREATE TABLE public.anos_letivos (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id    uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  nome         text NOT NULL,
  data_inicio  date NOT NULL,
  data_fim     date NOT NULL,
  regime       text NOT NULL,
  oferta       text NOT NULL DEFAULT 'regular',
  situacao     text NOT NULL DEFAULT 'planejamento',
  criado_por   uuid,
  atualizado_por uuid,
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT anos_letivos_nome_ck CHECK (length(btrim(nome)) BETWEEN 1 AND 60),
  CONSTRAINT anos_letivos_datas_ck CHECK (data_fim > data_inicio AND data_fim - data_inicio <= 731),
  CONSTRAINT anos_letivos_regime_ck CHECK (regime IN ('bimestral', 'trimestral', 'semestral', 'personalizado')),
  CONSTRAINT anos_letivos_situacao_ck CHECK (situacao IN ('planejamento', 'em_andamento', 'encerrado')),
  -- Offering vocabulary reuses cursos.nivel (livre, tecnico, graduacao, pos, eja, from
  -- 001) plus regular and contraturno. Closed list: a typo cannot open a new calendar
  -- that escapes the same-offering overlap rule.
  CONSTRAINT anos_letivos_oferta_ck CHECK (oferta IN ('regular', 'eja', 'tecnico', 'contraturno', 'livre', 'graduacao', 'pos')),
  CONSTRAINT anos_letivos_criador_tenant_fk_sc005 FOREIGN KEY (criado_por, tenant_id)
    REFERENCES public.usuarios(id, tenant_id) ON DELETE SET NULL (criado_por),
  CONSTRAINT anos_letivos_atualizador_tenant_fk_sc005 FOREIGN KEY (atualizado_por, tenant_id)
    REFERENCES public.usuarios(id, tenant_id) ON DELETE SET NULL (atualizado_por)
);
CREATE UNIQUE INDEX anos_letivos_id_tenant_key_sc005 ON public.anos_letivos(id, tenant_id);
CREATE UNIQUE INDEX anos_letivos_tenant_oferta_nome_key_sc005
  ON public.anos_letivos(tenant_id, oferta, lower(regexp_replace(btrim(nome), '\s+', ' ', 'g')));
CREATE INDEX anos_letivos_tenant_oferta_inicio_sc005 ON public.anos_letivos(tenant_id, oferta, data_inicio);

CREATE TABLE public.periodos_letivos (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id      uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  ano_letivo_id  uuid NOT NULL,
  ordem          smallint NOT NULL,
  nome           text NOT NULL,
  data_inicio    date NOT NULL,
  data_fim       date NOT NULL,
  atualizado_por uuid,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT periodos_letivos_atualizador_tenant_fk_sc005 FOREIGN KEY (atualizado_por, tenant_id)
    REFERENCES public.usuarios(id, tenant_id) ON DELETE SET NULL (atualizado_por),
  CONSTRAINT periodos_letivos_ordem_ck CHECK (ordem BETWEEN 1 AND 12),
  CONSTRAINT periodos_letivos_nome_ck CHECK (length(btrim(nome)) BETWEEN 1 AND 60),
  CONSTRAINT periodos_letivos_datas_ck CHECK (data_fim >= data_inicio),
  CONSTRAINT periodos_letivos_ano_tenant_fk_sc005 FOREIGN KEY (ano_letivo_id, tenant_id)
    REFERENCES public.anos_letivos(id, tenant_id) ON DELETE NO ACTION,
  CONSTRAINT periodos_letivos_ano_ordem_key_sc005 UNIQUE (ano_letivo_id, ordem)
);
CREATE UNIQUE INDEX periodos_letivos_id_tenant_key_sc005 ON public.periodos_letivos(id, tenant_id);
CREATE INDEX periodos_letivos_ano_tenant_sc005 ON public.periodos_letivos(ano_letivo_id, tenant_id);

-- Additive, nullable link: legacy classes keep NULL and keep working unchanged.
ALTER TABLE public.turmas ADD COLUMN ano_letivo_id uuid;
ALTER TABLE public.turmas ADD CONSTRAINT turmas_ano_letivo_tenant_fk_sc005
  FOREIGN KEY (ano_letivo_id, tenant_id) REFERENCES public.anos_letivos(id, tenant_id) ON DELETE NO ACTION;
CREATE INDEX turmas_ano_letivo_tenant_sc005 ON public.turmas(ano_letivo_id, tenant_id);
-- Duplicate rule (only for classes linked to a year): same school, year, course and
-- unit cannot hold two classes whose names differ only in case/whitespace.
CREATE UNIQUE INDEX turmas_ano_curso_unidade_nome_key_sc005
  ON public.turmas(tenant_id, ano_letivo_id, curso_id, unidade_id, lower(regexp_replace(btrim(nome), '\s+', ' ', 'g')))
  WHERE ano_letivo_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- 2. Integrity triggers (deterministic, independent of RLS visibility)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sc005_guard_ano_letivo()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_ordem_rank text[] := ARRAY['planejamento', 'em_andamento', 'encerrado'];
BEGIN
  -- An application session may only write its own school (checked before any
  -- lookup, so another school's ids cannot be probed through trigger messages).
  IF auth.uid() IS NOT NULL AND NEW.tenant_id IS DISTINCT FROM public.current_tenant_id() THEN
    RAISE EXCEPTION 'escrita fora da escola da sessao' USING ERRCODE = '42501';
  END IF;
  -- Serialises year writes per school and offering so the overlap check cannot race.
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('kora.sc005.ano:' || NEW.tenant_id::text || ':' || NEW.oferta, 0));

  IF TG_OP = 'INSERT' THEN
    IF NEW.situacao = 'encerrado' THEN
      RAISE EXCEPTION 'ano letivo nao pode ser criado ja encerrado' USING ERRCODE = '23514';
    END IF;
    NEW.criado_por := public.current_usuario_id();
    NEW.atualizado_por := NULL;
    NEW.created_at := now();
  ELSE
    IF NEW.id IS DISTINCT FROM OLD.id OR NEW.tenant_id IS DISTINCT FROM OLD.tenant_id
       OR NEW.created_at IS DISTINCT FROM OLD.created_at OR NEW.criado_por IS DISTINCT FROM OLD.criado_por THEN
      RAISE EXCEPTION 'campos estruturais do ano letivo sao imutaveis' USING ERRCODE = '42501';
    END IF;
    IF OLD.situacao = 'encerrado' THEN
      RAISE EXCEPTION 'ano letivo encerrado nao pode ser alterado' USING ERRCODE = '23514';
    END IF;
    IF array_position(v_ordem_rank, NEW.situacao) < array_position(v_ordem_rank, OLD.situacao) THEN
      RAISE EXCEPTION 'situacao do ano letivo so avanca (planejamento, em_andamento, encerrado)' USING ERRCODE = '23514';
    END IF;
    -- Configurable data may be corrected only while the year is still being planned.
    IF OLD.situacao <> 'planejamento' AND (
         NEW.nome IS DISTINCT FROM OLD.nome OR NEW.data_inicio IS DISTINCT FROM OLD.data_inicio
      OR NEW.data_fim IS DISTINCT FROM OLD.data_fim OR NEW.regime IS DISTINCT FROM OLD.regime
      OR NEW.oferta IS DISTINCT FROM OLD.oferta) THEN
      RAISE EXCEPTION 'ano letivo so pode ser corrigido em planejamento' USING ERRCODE = '23514';
    END IF;
    IF NEW.regime IS DISTINCT FROM OLD.regime AND EXISTS (
      SELECT 1 FROM public.periodos_letivos p
      WHERE p.ano_letivo_id = OLD.id
        AND p.ordem > CASE NEW.regime WHEN 'bimestral' THEN 4 WHEN 'trimestral' THEN 3 WHEN 'semestral' THEN 2 ELSE 12 END
    ) THEN
      RAISE EXCEPTION 'regime incompativel com os periodos ja cadastrados' USING ERRCODE = '23514';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.periodos_letivos p
      WHERE p.ano_letivo_id = OLD.id AND (p.data_inicio < NEW.data_inicio OR p.data_fim > NEW.data_fim)
    ) OR EXISTS (
      SELECT 1 FROM public.turmas t
      WHERE t.ano_letivo_id = OLD.id
        AND ((t.data_inicio IS NOT NULL AND t.data_inicio < NEW.data_inicio)
          OR (t.data_fim IS NOT NULL AND t.data_fim > NEW.data_fim))
    ) THEN
      RAISE EXCEPTION 'datas do ano letivo deixariam periodos ou turmas fora do ano' USING ERRCODE = '23514';
    END IF;
    NEW.atualizado_por := public.current_usuario_id();
    NEW.updated_at := now();
  END IF;

  -- Overlap and name uniqueness are per school AND offering: regular and EJA (for
  -- example) may run simultaneous calendars; two years of one offering may not.
  IF EXISTS (
    SELECT 1 FROM public.anos_letivos a
    WHERE a.tenant_id = NEW.tenant_id AND a.oferta = NEW.oferta AND a.id <> NEW.id
      AND a.data_inicio <= NEW.data_fim AND a.data_fim >= NEW.data_inicio
  ) THEN
    RAISE EXCEPTION 'ano letivo sobreposto a outro ano letivo da mesma oferta nesta escola' USING ERRCODE = '23514';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.anos_letivos a
    WHERE a.tenant_id = NEW.tenant_id AND a.oferta = NEW.oferta AND a.id <> NEW.id
      AND lower(regexp_replace(btrim(a.nome), '\s+', ' ', 'g')) = lower(regexp_replace(btrim(NEW.nome), '\s+', ' ', 'g'))
  ) THEN
    RAISE EXCEPTION 'ja existe ano letivo com este nome nesta oferta da escola' USING ERRCODE = '23505';
  END IF;
  RETURN NEW;
END
$$;

CREATE OR REPLACE FUNCTION public.sc005_guard_periodo_letivo()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_ano public.anos_letivos%ROWTYPE;
  v_max smallint;
BEGIN
  IF TG_OP = 'UPDATE' AND (NEW.id IS DISTINCT FROM OLD.id OR NEW.tenant_id IS DISTINCT FROM OLD.tenant_id
     OR NEW.ano_letivo_id IS DISTINCT FROM OLD.ano_letivo_id OR NEW.created_at IS DISTINCT FROM OLD.created_at) THEN
    RAISE EXCEPTION 'campos estruturais do periodo letivo sao imutaveis' USING ERRCODE = '42501';
  END IF;

  -- An application session may only write its own school (checked before any
  -- lookup, so another school's ids cannot be probed through trigger messages).
  IF auth.uid() IS NOT NULL AND NEW.tenant_id IS DISTINCT FROM public.current_tenant_id() THEN
    RAISE EXCEPTION 'escrita fora da escola da sessao' USING ERRCODE = '42501';
  END IF;
  -- Row lock on the parent year serialises sibling writes (overlap/order checks).
  SELECT * INTO v_ano FROM public.anos_letivos a WHERE a.id = NEW.ano_letivo_id FOR UPDATE;
  IF NOT FOUND OR v_ano.tenant_id IS DISTINCT FROM NEW.tenant_id THEN
    RAISE EXCEPTION 'ano letivo nao encontrado nesta escola' USING ERRCODE = '23514';
  END IF;
  IF v_ano.situacao = 'encerrado' THEN
    RAISE EXCEPTION 'ano letivo encerrado nao aceita alteracao de periodos' USING ERRCODE = '23514';
  END IF;
  -- Corrections of an existing period only while the year is in planejamento.
  IF TG_OP = 'UPDATE' AND v_ano.situacao <> 'planejamento' THEN
    RAISE EXCEPTION 'periodo so pode ser corrigido com o ano em planejamento' USING ERRCODE = '23514';
  END IF;

  v_max := CASE v_ano.regime WHEN 'bimestral' THEN 4 WHEN 'trimestral' THEN 3 WHEN 'semestral' THEN 2 ELSE 12 END;
  IF NEW.ordem > v_max THEN
    RAISE EXCEPTION 'ordem do periodo excede o regime % do ano letivo', v_ano.regime USING ERRCODE = '23514';
  END IF;
  IF NEW.data_inicio < v_ano.data_inicio OR NEW.data_fim > v_ano.data_fim THEN
    RAISE EXCEPTION 'periodo fora das datas do ano letivo' USING ERRCODE = '23514';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.periodos_letivos p
    WHERE p.ano_letivo_id = NEW.ano_letivo_id AND p.id <> NEW.id
      AND p.data_inicio <= NEW.data_fim AND p.data_fim >= NEW.data_inicio
  ) THEN
    RAISE EXCEPTION 'periodo sobreposto a outro periodo do mesmo ano letivo' USING ERRCODE = '23514';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.periodos_letivos p
    WHERE p.ano_letivo_id = NEW.ano_letivo_id AND p.id <> NEW.id
      AND ((p.ordem < NEW.ordem AND p.data_fim >= NEW.data_inicio)
        OR (p.ordem > NEW.ordem AND p.data_inicio <= NEW.data_fim))
  ) THEN
    RAISE EXCEPTION 'ordem do periodo incoerente com as datas dos demais periodos' USING ERRCODE = '23514';
  END IF;

  IF TG_OP = 'INSERT' THEN
    NEW.created_at := now();
    NEW.atualizado_por := NULL;
  ELSE
    NEW.atualizado_por := public.current_usuario_id();
  END IF;
  NEW.updated_at := now();
  RETURN NEW;
END
$$;

CREATE OR REPLACE FUNCTION public.sc005_guard_turma_ano_letivo()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_ano public.anos_letivos%ROWTYPE;
BEGIN
  IF NEW.ano_letivo_id IS NULL THEN
    -- Legacy classes: unchanged behaviour. A class cannot be detached from its year.
    IF TG_OP = 'UPDATE' AND OLD.ano_letivo_id IS NOT NULL THEN
      RAISE EXCEPTION 'turma nao pode ser desvinculada do ano letivo' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
  END IF;
  -- An application session may only write its own school (checked before any
  -- lookup, so another school's ids cannot be probed through trigger messages).
  IF auth.uid() IS NOT NULL AND NEW.tenant_id IS DISTINCT FROM public.current_tenant_id() THEN
    RAISE EXCEPTION 'escrita fora da escola da sessao' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_ano FROM public.anos_letivos a WHERE a.id = NEW.ano_letivo_id FOR SHARE;
  IF NOT FOUND OR v_ano.tenant_id IS DISTINCT FROM NEW.tenant_id THEN
    RAISE EXCEPTION 'ano letivo nao encontrado nesta escola' USING ERRCODE = '23514';
  END IF;
  IF v_ano.situacao = 'encerrado'
     AND (TG_OP = 'INSERT' OR NEW.ano_letivo_id IS DISTINCT FROM OLD.ano_letivo_id) THEN
    RAISE EXCEPTION 'ano letivo encerrado nao aceita novas turmas' USING ERRCODE = '23514';
  END IF;
  IF TG_OP = 'UPDATE' AND OLD.ano_letivo_id IS NOT NULL AND NEW.ano_letivo_id IS DISTINCT FROM OLD.ano_letivo_id THEN
    RAISE EXCEPTION 'turma nao pode trocar de ano letivo' USING ERRCODE = '23514';
  END IF;
  IF NEW.unidade_id IS NULL THEN
    RAISE EXCEPTION 'turma vinculada a ano letivo exige unidade' USING ERRCODE = '23514';
  END IF;
  IF (NEW.data_inicio IS NOT NULL AND NEW.data_inicio < v_ano.data_inicio)
     OR (NEW.data_fim IS NOT NULL AND NEW.data_fim > v_ano.data_fim)
     OR (NEW.data_inicio IS NOT NULL AND NEW.data_fim IS NOT NULL AND NEW.data_fim < NEW.data_inicio) THEN
    RAISE EXCEPTION 'datas da turma fora do ano letivo' USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_sc005_ano_letivo_guard
  BEFORE INSERT OR UPDATE ON public.anos_letivos
  FOR EACH ROW EXECUTE FUNCTION public.sc005_guard_ano_letivo();
CREATE TRIGGER trg_sc005_periodo_letivo_guard
  BEFORE INSERT OR UPDATE ON public.periodos_letivos
  FOR EACH ROW EXECUTE FUNCTION public.sc005_guard_periodo_letivo();
CREATE TRIGGER trg_sc005_turma_ano_letivo_guard
  BEFORE INSERT OR UPDATE OF ano_letivo_id, tenant_id, unidade_id, data_inicio, data_fim ON public.turmas
  FOR EACH ROW EXECUTE FUNCTION public.sc005_guard_turma_ano_letivo();

-- Trigger functions are never callable by application roles (model of 051).
REVOKE EXECUTE ON FUNCTION public.sc005_guard_ano_letivo() FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.sc005_guard_periodo_letivo() FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.sc005_guard_turma_ano_letivo() FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 3. RLS and least-privilege ACL
-- ---------------------------------------------------------------------------
ALTER TABLE public.anos_letivos ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.periodos_letivos ENABLE ROW LEVEL SECURITY;

-- Removes whatever default privileges (Supabase grants every table privilege to
-- anon/authenticated by default) gave to the application roles, then grants back
-- only what the official flows need. No DELETE: history is preserved.
REVOKE ALL ON TABLE public.anos_letivos, public.periodos_letivos FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT ON TABLE public.anos_letivos, public.periodos_letivos TO authenticated;
-- Column-level UPDATE: only configurable data (corrections, planning only — enforced
-- by trg_sc005_ano_letivo_guard / trg_sc005_periodo_letivo_guard) and situacao.
-- Identity, tenant, ordem, authorship and timestamps are never client-writable.
GRANT UPDATE (situacao, nome, data_inicio, data_fim, regime, oferta) ON TABLE public.anos_letivos TO authenticated;
GRANT UPDATE (nome, data_inicio, data_fim) ON TABLE public.periodos_letivos TO authenticated;

-- Management only (gestor/super_admin of the same school). Teachers, students,
-- guardians and other schools see nothing; anon has no grant at all.
CREATE POLICY anos_letivos_staff_select ON public.anos_letivos
  FOR SELECT TO authenticated
  USING (tenant_id = public.current_tenant_id() AND public.is_staff());
CREATE POLICY anos_letivos_staff_insert ON public.anos_letivos
  FOR INSERT TO authenticated
  WITH CHECK (tenant_id = public.current_tenant_id() AND public.is_staff());
CREATE POLICY anos_letivos_staff_update ON public.anos_letivos
  FOR UPDATE TO authenticated
  USING (tenant_id = public.current_tenant_id() AND public.is_staff())
  WITH CHECK (tenant_id = public.current_tenant_id() AND public.is_staff());
CREATE POLICY periodos_letivos_staff_select ON public.periodos_letivos
  FOR SELECT TO authenticated
  USING (tenant_id = public.current_tenant_id() AND public.is_staff());
CREATE POLICY periodos_letivos_staff_insert ON public.periodos_letivos
  FOR INSERT TO authenticated
  WITH CHECK (tenant_id = public.current_tenant_id() AND public.is_staff());
CREATE POLICY periodos_letivos_staff_update ON public.periodos_letivos
  FOR UPDATE TO authenticated
  USING (tenant_id = public.current_tenant_id() AND public.is_staff())
  WITH CHECK (tenant_id = public.current_tenant_id() AND public.is_staff());

-- ---------------------------------------------------------------------------
-- 4. Official RPCs (SECURITY INVOKER: RLS above is the authority)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.criar_ano_letivo(
  p_nome text, p_data_inicio date, p_data_fim date, p_regime text, p_oferta text DEFAULT 'regular'
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_tenant uuid;
  v_nome text := regexp_replace(btrim(coalesce(p_nome, '')), '\s+', ' ', 'g');
  v_id uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'gestao ativa da escola requerida' USING ERRCODE = '42501';
  END IF;
  v_tenant := public.current_tenant_id();
  IF length(v_nome) NOT BETWEEN 1 AND 60 THEN
    RAISE EXCEPTION 'nome do ano letivo invalido' USING ERRCODE = '22023';
  END IF;
  IF p_data_inicio IS NULL OR p_data_fim IS NULL OR p_data_fim <= p_data_inicio
     OR p_data_fim - p_data_inicio > 731 THEN
    RAISE EXCEPTION 'datas do ano letivo invalidas' USING ERRCODE = '22023';
  END IF;
  IF p_regime IS NULL OR p_regime NOT IN ('bimestral', 'trimestral', 'semestral', 'personalizado') THEN
    RAISE EXCEPTION 'regime do ano letivo invalido' USING ERRCODE = '22023';
  END IF;
  IF p_oferta IS NULL OR p_oferta NOT IN ('regular', 'eja', 'tecnico', 'contraturno', 'livre', 'graduacao', 'pos') THEN
    RAISE EXCEPTION 'oferta do ano letivo invalida' USING ERRCODE = '22023';
  END IF;
  BEGIN
    INSERT INTO public.anos_letivos(tenant_id, nome, data_inicio, data_fim, regime, oferta)
    VALUES (v_tenant, v_nome, p_data_inicio, p_data_fim, p_regime, p_oferta)
    RETURNING id INTO v_id;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'ja existe ano letivo com este nome nesta oferta da escola' USING ERRCODE = '23505';
  END;
  RETURN v_id;
END
$$;

-- Planning-only correction of a year's configurable data. The guard trigger
-- re-validates planning state, dates, regime vs periods, linked classes, overlap
-- and name within the offering; RLS limits the row to the session's school.
CREATE OR REPLACE FUNCTION public.corrigir_ano_letivo(
  p_ano_letivo_id uuid, p_nome text, p_data_inicio date, p_data_fim date, p_regime text, p_oferta text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_nome text := regexp_replace(btrim(coalesce(p_nome, '')), '\s+', ' ', 'g');
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'gestao ativa da escola requerida' USING ERRCODE = '42501';
  END IF;
  IF length(v_nome) NOT BETWEEN 1 AND 60 THEN
    RAISE EXCEPTION 'nome do ano letivo invalido' USING ERRCODE = '22023';
  END IF;
  IF p_data_inicio IS NULL OR p_data_fim IS NULL OR p_data_fim <= p_data_inicio
     OR p_data_fim - p_data_inicio > 731 THEN
    RAISE EXCEPTION 'datas do ano letivo invalidas' USING ERRCODE = '22023';
  END IF;
  IF p_regime IS NULL OR p_regime NOT IN ('bimestral', 'trimestral', 'semestral', 'personalizado') THEN
    RAISE EXCEPTION 'regime do ano letivo invalido' USING ERRCODE = '22023';
  END IF;
  IF p_oferta IS NULL OR p_oferta NOT IN ('regular', 'eja', 'tecnico', 'contraturno', 'livre', 'graduacao', 'pos') THEN
    RAISE EXCEPTION 'oferta do ano letivo invalida' USING ERRCODE = '22023';
  END IF;
  BEGIN
    UPDATE public.anos_letivos
    SET nome = v_nome, data_inicio = p_data_inicio, data_fim = p_data_fim, regime = p_regime, oferta = p_oferta
    WHERE id = p_ano_letivo_id AND tenant_id = public.current_tenant_id();
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'ja existe ano letivo com este nome nesta oferta da escola' USING ERRCODE = '23505';
  END;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ano letivo nao encontrado nesta escola' USING ERRCODE = '23514';
  END IF;
  RETURN true;
END
$$;

CREATE OR REPLACE FUNCTION public.criar_periodo_letivo(
  p_ano_letivo_id uuid, p_ordem integer, p_nome text, p_data_inicio date, p_data_fim date
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_tenant uuid;
  v_nome text := regexp_replace(btrim(coalesce(p_nome, '')), '\s+', ' ', 'g');
  v_id uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'gestao ativa da escola requerida' USING ERRCODE = '42501';
  END IF;
  v_tenant := public.current_tenant_id();
  IF p_ano_letivo_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.anos_letivos a WHERE a.id = p_ano_letivo_id AND a.tenant_id = v_tenant
  ) THEN
    RAISE EXCEPTION 'ano letivo nao encontrado nesta escola' USING ERRCODE = '23514';
  END IF;
  IF p_ordem IS NULL OR p_ordem NOT BETWEEN 1 AND 12 THEN
    RAISE EXCEPTION 'ordem do periodo invalida' USING ERRCODE = '22023';
  END IF;
  IF length(v_nome) NOT BETWEEN 1 AND 60 THEN
    RAISE EXCEPTION 'nome do periodo invalido' USING ERRCODE = '22023';
  END IF;
  IF p_data_inicio IS NULL OR p_data_fim IS NULL OR p_data_fim < p_data_inicio THEN
    RAISE EXCEPTION 'datas do periodo invalidas' USING ERRCODE = '22023';
  END IF;
  BEGIN
    INSERT INTO public.periodos_letivos(tenant_id, ano_letivo_id, ordem, nome, data_inicio, data_fim)
    VALUES (v_tenant, p_ano_letivo_id, p_ordem, v_nome, p_data_inicio, p_data_fim)
    RETURNING id INTO v_id;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'ja existe periodo com esta ordem neste ano letivo' USING ERRCODE = '23505';
  END;
  RETURN v_id;
END
$$;

-- Planning-only correction of a period's name and dates (ordem is fixed). The guard
-- trigger re-validates planning state, year bounds, overlap and order coherence.
CREATE OR REPLACE FUNCTION public.corrigir_periodo_letivo(
  p_periodo_id uuid, p_nome text, p_data_inicio date, p_data_fim date
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_nome text := regexp_replace(btrim(coalesce(p_nome, '')), '\s+', ' ', 'g');
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'gestao ativa da escola requerida' USING ERRCODE = '42501';
  END IF;
  IF length(v_nome) NOT BETWEEN 1 AND 60 THEN
    RAISE EXCEPTION 'nome do periodo invalido' USING ERRCODE = '22023';
  END IF;
  IF p_data_inicio IS NULL OR p_data_fim IS NULL OR p_data_fim < p_data_inicio THEN
    RAISE EXCEPTION 'datas do periodo invalidas' USING ERRCODE = '22023';
  END IF;
  UPDATE public.periodos_letivos
  SET nome = v_nome, data_inicio = p_data_inicio, data_fim = p_data_fim
  WHERE id = p_periodo_id AND tenant_id = public.current_tenant_id();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'periodo letivo nao encontrado nesta escola' USING ERRCODE = '23514';
  END IF;
  RETURN true;
END
$$;

CREATE OR REPLACE FUNCTION public.alterar_situacao_ano_letivo(p_ano_letivo_id uuid, p_situacao text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'gestao ativa da escola requerida' USING ERRCODE = '42501';
  END IF;
  IF p_situacao IS NULL OR p_situacao NOT IN ('planejamento', 'em_andamento', 'encerrado') THEN
    RAISE EXCEPTION 'situacao do ano letivo invalida' USING ERRCODE = '22023';
  END IF;
  UPDATE public.anos_letivos SET situacao = p_situacao
  WHERE id = p_ano_letivo_id AND tenant_id = public.current_tenant_id();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ano letivo nao encontrado nesta escola' USING ERRCODE = '23514';
  END IF;
  RETURN true;
END
$$;

-- Official class creation. Uses the existing turmas model and its existing RLS
-- policy (turmas_write: same school + is_staff()). Grants no teacher access:
-- assignments stay exclusively with create_teacher_assignment (SC-004).
CREATE OR REPLACE FUNCTION public.criar_turma(
  p_ano_letivo_id uuid, p_curso_id uuid, p_unidade_id uuid, p_nome text,
  p_max_alunos integer DEFAULT NULL, p_data_inicio date DEFAULT NULL, p_data_fim date DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_tenant uuid;
  v_nome text := regexp_replace(btrim(coalesce(p_nome, '')), '\s+', ' ', 'g');
  v_ano public.anos_letivos%ROWTYPE;
  v_inicio date;
  v_fim date;
  v_id uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'gestao ativa da escola requerida' USING ERRCODE = '42501';
  END IF;
  v_tenant := public.current_tenant_id();
  IF length(v_nome) NOT BETWEEN 1 AND 80 THEN
    RAISE EXCEPTION 'nome da turma invalido' USING ERRCODE = '22023';
  END IF;
  IF p_max_alunos IS NOT NULL AND p_max_alunos NOT BETWEEN 1 AND 1000 THEN
    RAISE EXCEPTION 'capacidade da turma invalida' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_ano FROM public.anos_letivos a
  WHERE a.id = p_ano_letivo_id AND a.tenant_id = v_tenant;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ano letivo nao encontrado nesta escola' USING ERRCODE = '23514';
  END IF;
  IF v_ano.situacao = 'encerrado' THEN
    RAISE EXCEPTION 'ano letivo encerrado nao aceita novas turmas' USING ERRCODE = '23514';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.cursos c WHERE c.id = p_curso_id AND c.tenant_id = v_tenant AND c.ativo IS TRUE
  ) THEN
    RAISE EXCEPTION 'curso nao encontrado ou inativo nesta escola' USING ERRCODE = '23514';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.unidades u WHERE u.id = p_unidade_id AND u.tenant_id = v_tenant AND u.ativo IS TRUE
  ) THEN
    RAISE EXCEPTION 'unidade nao encontrada ou inativa nesta escola' USING ERRCODE = '23514';
  END IF;

  v_inicio := coalesce(p_data_inicio, v_ano.data_inicio);
  v_fim := coalesce(p_data_fim, v_ano.data_fim);
  IF v_inicio < v_ano.data_inicio OR v_fim > v_ano.data_fim OR v_fim < v_inicio THEN
    RAISE EXCEPTION 'datas da turma fora do ano letivo' USING ERRCODE = '23514';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.turmas t
    WHERE t.tenant_id = v_tenant AND t.ano_letivo_id = v_ano.id AND t.curso_id = p_curso_id
      AND t.unidade_id = p_unidade_id
      AND lower(regexp_replace(btrim(t.nome), '\s+', ' ', 'g')) = lower(v_nome)
  ) THEN
    RAISE EXCEPTION 'ja existe turma com este nome neste ano letivo, curso e unidade' USING ERRCODE = '23505';
  END IF;

  BEGIN
    INSERT INTO public.turmas(tenant_id, curso_id, unidade_id, ano_letivo_id, nome, data_inicio, data_fim, max_alunos, ativa)
    VALUES (v_tenant, p_curso_id, p_unidade_id, v_ano.id, v_nome, v_inicio, v_fim, p_max_alunos, true)
    RETURNING id INTO v_id;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'ja existe turma com este nome neste ano letivo, curso e unidade' USING ERRCODE = '23505';
  END;
  RETURN v_id;
END
$$;

REVOKE ALL ON FUNCTION public.criar_ano_letivo(text, date, date, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.corrigir_ano_letivo(uuid, text, date, date, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.corrigir_periodo_letivo(uuid, text, date, date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.criar_periodo_letivo(uuid, integer, text, date, date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.alterar_situacao_ano_letivo(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.criar_turma(uuid, uuid, uuid, text, integer, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.criar_ano_letivo(text, date, date, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.corrigir_ano_letivo(uuid, text, date, date, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.corrigir_periodo_letivo(uuid, text, date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.criar_periodo_letivo(uuid, integer, text, date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.alterar_situacao_ano_letivo(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.criar_turma(uuid, uuid, uuid, text, integer, date, date) TO authenticated;

-- ---------------------------------------------------------------------------
-- 5. Postconditions (any violation aborts and rolls back the migration)
-- ---------------------------------------------------------------------------
DO $postconditions$
DECLARE
  v_open text;
BEGIN
  IF NOT (SELECT relrowsecurity FROM pg_catalog.pg_class WHERE oid = 'public.anos_letivos'::regclass)
     OR NOT (SELECT relrowsecurity FROM pg_catalog.pg_class WHERE oid = 'public.periodos_letivos'::regclass) THEN
    RAISE EXCEPTION 'KORA 053 POSTCONDITION: RLS disabled on SC-005 tables' USING ERRCODE = '42501';
  END IF;

  -- P1: anon (and every role anon can reach) has no table privilege at all.
  SELECT string_agg(format('%s:%s:%s', actor.rolname, rel, priv), ', ') INTO v_open
  FROM unnest(ARRAY['public.anos_letivos', 'public.periodos_letivos']) AS rel
  CROSS JOIN unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) AS priv
  CROSS JOIN pg_catalog.pg_roles actor
  WHERE (actor.rolname = 'anon' OR pg_catalog.pg_has_role('anon', actor.oid, 'MEMBER'))
    AND (pg_catalog.has_table_privilege(actor.oid, rel, priv)
      OR (priv IN ('SELECT', 'INSERT', 'UPDATE', 'REFERENCES')
          AND pg_catalog.has_any_column_privilege(actor.oid, rel, priv)));
  IF v_open IS NOT NULL THEN
    RAISE EXCEPTION 'KORA 053 POSTCONDITION: anon privilege open: %', v_open USING ERRCODE = '42501';
  END IF;

  -- P2: authenticated has exactly SELECT+INSERT (table level) and column-level UPDATE on
  -- the configurable columns only: anos_letivos(situacao, nome, data_inicio, data_fim,
  -- regime, oferta) and periodos_letivos(nome, data_inicio, data_fim).
  SELECT string_agg(format('%s:%s', rel, priv), ', ') INTO v_open
  FROM unnest(ARRAY['public.anos_letivos', 'public.periodos_letivos']) AS rel
  CROSS JOIN unnest(ARRAY['UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) AS priv
  WHERE pg_catalog.has_table_privilege('authenticated', rel, priv);
  IF v_open IS NOT NULL
     OR NOT pg_catalog.has_table_privilege('authenticated', 'public.anos_letivos', 'SELECT')
     OR NOT pg_catalog.has_table_privilege('authenticated', 'public.anos_letivos', 'INSERT')
     OR NOT pg_catalog.has_table_privilege('authenticated', 'public.periodos_letivos', 'SELECT')
     OR NOT pg_catalog.has_table_privilege('authenticated', 'public.periodos_letivos', 'INSERT')
     OR (SELECT array_agg(a.attname::text ORDER BY a.attname) FROM pg_catalog.pg_attribute a
         WHERE a.attrelid = 'public.anos_letivos'::regclass AND a.attnum > 0 AND NOT a.attisdropped
           AND pg_catalog.has_column_privilege('authenticated', 'public.anos_letivos', a.attname, 'UPDATE'))
        IS DISTINCT FROM ARRAY['data_fim', 'data_inicio', 'nome', 'oferta', 'regime', 'situacao']
     OR (SELECT array_agg(a.attname::text ORDER BY a.attname) FROM pg_catalog.pg_attribute a
         WHERE a.attrelid = 'public.periodos_letivos'::regclass AND a.attnum > 0 AND NOT a.attisdropped
           AND pg_catalog.has_column_privilege('authenticated', 'public.periodos_letivos', a.attname, 'UPDATE'))
        IS DISTINCT FROM ARRAY['data_fim', 'data_inicio', 'nome'] THEN
    RAISE EXCEPTION 'KORA 053 POSTCONDITION: authenticated ACL differs from SELECT/INSERT + configurable column UPDATE: %',
      coalesce(v_open, 'column/table grant mismatch') USING ERRCODE = '42501';
  END IF;

  -- P3: RPCs are SECURITY INVOKER, not executable by anon/PUBLIC, executable by authenticated.
  SELECT string_agg(f::text, ', ') INTO v_open
  FROM unnest(ARRAY[
    'public.criar_ano_letivo(text,date,date,text,text)'::regprocedure,
    'public.corrigir_ano_letivo(uuid,text,date,date,text,text)'::regprocedure,
    'public.corrigir_periodo_letivo(uuid,text,date,date)'::regprocedure,
    'public.criar_periodo_letivo(uuid,integer,text,date,date)'::regprocedure,
    'public.alterar_situacao_ano_letivo(uuid,text)'::regprocedure,
    'public.criar_turma(uuid,uuid,uuid,text,integer,date,date)'::regprocedure]) AS f
  WHERE (SELECT prosecdef FROM pg_catalog.pg_proc WHERE oid = f)
     OR pg_catalog.has_function_privilege('anon', f, 'EXECUTE')
     OR NOT pg_catalog.has_function_privilege('authenticated', f, 'EXECUTE')
     OR EXISTS (SELECT 1 FROM pg_catalog.pg_proc p CROSS JOIN LATERAL pg_catalog.aclexplode(coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))) x
                WHERE p.oid = f AND x.grantee = 0);
  IF v_open IS NOT NULL THEN
    RAISE EXCEPTION 'KORA 053 POSTCONDITION: RPC security/ACL mismatch: %', v_open USING ERRCODE = '42501';
  END IF;

  -- P4: integrity trigger functions are not executable by any application role.
  SELECT string_agg(format('%s:%s', r, f::text), ', ') INTO v_open
  FROM unnest(ARRAY[
    'public.sc005_guard_ano_letivo()'::regprocedure,
    'public.sc005_guard_periodo_letivo()'::regprocedure,
    'public.sc005_guard_turma_ano_letivo()'::regprocedure]) AS f
  CROSS JOIN unnest(ARRAY['anon', 'authenticated', 'service_role']) AS r
  WHERE to_regrole(r) IS NOT NULL AND pg_catalog.has_function_privilege(r, f, 'EXECUTE');
  IF v_open IS NOT NULL THEN
    RAISE EXCEPTION 'KORA 053 POSTCONDITION: trigger function executable: %', v_open USING ERRCODE = '42501';
  END IF;

  -- P5: legacy classes were not backfilled.
  IF EXISTS (SELECT 1 FROM public.turmas WHERE ano_letivo_id IS NOT NULL) THEN
    RAISE EXCEPTION 'KORA 053 POSTCONDITION: legacy classes were linked to a year' USING ERRCODE = '23514';
  END IF;
END
$postconditions$;

COMMIT;
