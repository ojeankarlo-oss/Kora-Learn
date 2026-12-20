-- KORA LEARN — Migration 054: SC-008 (responsáveis) — vínculos explícitos responsável ↔ aluno
-- PKG-1. Forward-only and additive. Historical migrations 001–053 are untouched.
--
-- Scope (and nothing else):
--   1. public.vinculos_responsavel_aluno — explicit, school-scoped link between a
--      responsável (usuarios.perfil = 'responsavel') and a student (perfil = 'aluno').
--      One responsável may be linked to several students; a revoked link is never
--      deleted and never editable (history and traceability are preserved).
--   2. RPCs (SECURITY INVOKER): criar_responsavel (reuses the existing invite model of
--      migration 039: criar_convite_vinculo / vincular_minha_conta), criar_vinculo_responsavel,
--      atualizar_vinculo_responsavel and revogar_vinculo_responsavel. Authority comes
--      from RLS + is_staff(); tenant identity always comes from the session.
--   3. Read-only portal policies for the responsável on the linked students only:
--      matriculas, presencas, registros_aula (classes where a linked student is
--      enrolled), avaliacao_tentativas and usuarios (the linked children's rows).
--      Access is decided by SECURITY DEFINER helpers that resolve only from
--      current_usuario_id() and current_tenant_id(): the client never passes "who I am".
--
-- Not touched: authentication (auth.users), existing grants of existing tables,
-- Payments, SC-004 assignments, SC-005 calendars, grades/boletim (SC-012) and the
-- enrollment rules (SC-009). Professors get no new access to guardians or to
-- anything else; the existing matriculas_select_self / presencas_select_proprio /
-- tentativas_aluno / usuarios_select_self policies stay exactly as they are.
--
-- History: authenticated has no DELETE on the new table. A link is created active;
-- it can be revoked once (ativo=false + revogado_em + revogado_por from the session +
-- mandatory motivo) and is frozen afterwards. Re-linking creates a new row, so the
-- previous link remains auditable. The guard trigger is SECURITY DEFINER with
-- search_path = '' and EXECUTE revoked from every application role (model of 051/053).

-- One transaction: a failed preflight or postcondition leaves nothing behind.
BEGIN;

-- ---------------------------------------------------------------------------
-- 0. Preflight (fail closed)
-- ---------------------------------------------------------------------------
DO $preflight$
BEGIN
  IF to_regclass('public.tenants') IS NULL OR to_regclass('public.usuarios') IS NULL
     OR to_regclass('public.usuario_vinculo_convites') IS NULL
     OR to_regprocedure('public.criar_convite_vinculo(uuid)') IS NULL
     OR to_regprocedure('public.current_tenant_id()') IS NULL
     OR to_regprocedure('public.current_usuario_id()') IS NULL
     OR to_regprocedure('public.is_staff()') IS NULL
     OR to_regclass('public.matriculas') IS NULL OR to_regclass('public.presencas') IS NULL
     OR to_regclass('public.registros_aula') IS NULL OR to_regclass('public.avaliacao_tentativas') IS NULL THEN
    RAISE EXCEPTION 'KORA 054: prerequisite school schema (039/042/039 invites) is incomplete' USING ERRCODE = '3F000';
  END IF;
  IF to_regclass('public.vinculos_responsavel_aluno') IS NOT NULL THEN
    RAISE EXCEPTION 'KORA 054: SC-008 objects already exist' USING ERRCODE = '42P07';
  END IF;
  IF to_regclass('public.usuarios_id_tenant_key_sc003') IS NULL THEN
    RAISE EXCEPTION 'KORA 054: migration 040 tenant key usuarios(id, tenant_id) is missing' USING ERRCODE = '3F000';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_enum e JOIN pg_catalog.pg_type t ON t.oid = e.enumtypid
                 WHERE t.typnamespace = 'public'::regnamespace AND t.typname = 'perfil_usuario'
                   AND e.enumlabel = 'responsavel') THEN
    RAISE EXCEPTION 'KORA 054: perfil_usuario has no responsavel' USING ERRCODE = '3F000';
  END IF;
END
$preflight$;

-- ---------------------------------------------------------------------------
-- 1. Table
-- ---------------------------------------------------------------------------
CREATE TABLE public.vinculos_responsavel_aluno (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id          uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  responsavel_id     uuid NOT NULL,
  aluno_id           uuid NOT NULL,
  parentesco         text NOT NULL,
  principal          boolean NOT NULL DEFAULT false,
  autorizado_retirar boolean NOT NULL DEFAULT false,
  ativo              boolean NOT NULL DEFAULT true,
  criado_por         uuid,
  revogado_por       uuid,
  revogado_em        timestamptz,
  revogado_motivo    text,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now(),
  -- Closed list (ASCII ids; labels live in the UI): pai, mae, avo (avô), avoa (avó),
  -- tio, tia, irmao, irma, padrasto, madrasta, tutor, outro. A typo cannot create a
  -- relationship nobody can interpret.
  CONSTRAINT vinculos_responsavel_parentesco_ck_sc008
    CHECK (parentesco IN ('pai', 'mae', 'avo', 'avoa', 'tio', 'tia', 'irmao', 'irma', 'padrasto', 'madrasta', 'tutor', 'outro')),
  CONSTRAINT vinculos_responsavel_nao_self_ck_sc008 CHECK (responsavel_id <> aluno_id),
  -- Active: no revocation data. Revoked: complete and final. Nothing in between.
  CONSTRAINT vinculos_responsavel_revogacao_ck_sc008 CHECK (
    (ativo IS TRUE AND revogado_em IS NULL AND revogado_por IS NULL AND revogado_motivo IS NULL)
    OR (ativo IS FALSE AND revogado_em IS NOT NULL AND revogado_por IS NOT NULL
        AND length(revogado_motivo) BETWEEN 3 AND 500)
  ),
  -- Both ends must be users of the same school (owner-level proof: the guard trigger
  -- is not the only barrier).
  CONSTRAINT vinculos_responsavel_tenant_fk_sc008 FOREIGN KEY (responsavel_id, tenant_id)
    REFERENCES public.usuarios(id, tenant_id) ON DELETE NO ACTION,
  CONSTRAINT vinculos_aluno_tenant_fk_sc008 FOREIGN KEY (aluno_id, tenant_id)
    REFERENCES public.usuarios(id, tenant_id) ON DELETE NO ACTION,
  CONSTRAINT vinculos_responsavel_criador_tenant_fk_sc008 FOREIGN KEY (criado_por, tenant_id)
    REFERENCES public.usuarios(id, tenant_id) ON DELETE SET NULL (criado_por),
  CONSTRAINT vinculos_responsavel_revogador_tenant_fk_sc008 FOREIGN KEY (revogado_por, tenant_id)
    REFERENCES public.usuarios(id, tenant_id) ON DELETE SET NULL (revogado_por)
);
CREATE UNIQUE INDEX vinculos_id_tenant_key_sc008 ON public.vinculos_responsavel_aluno(id, tenant_id);
-- At most one active link per responsável/aluno pair (race backstop for the RPC).
CREATE UNIQUE INDEX vinculos_ativos_key_sc008
  ON public.vinculos_responsavel_aluno(tenant_id, responsavel_id, aluno_id) WHERE ativo;
CREATE INDEX vinculos_aluno_ativos_sc008
  ON public.vinculos_responsavel_aluno(tenant_id, aluno_id) WHERE ativo;
CREATE INDEX vinculos_responsavel_sc008 ON public.vinculos_responsavel_aluno(tenant_id, responsavel_id);

-- ---------------------------------------------------------------------------
-- 2. Integrity trigger (deterministic, independent of RLS visibility)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sc008_guard_vinculo_responsavel()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_resp public.usuarios%ROWTYPE;
  v_aluno public.usuarios%ROWTYPE;
  v_motivo text := regexp_replace(btrim(coalesce(NEW.revogado_motivo, '')), '\s+', ' ', 'g');
BEGIN
  -- P2 (reaudit): authority of the SESSION ACTOR comes before any lookup. A non-staff
  -- session (professor, aluno, responsável) gets the same refusal whether the
  -- responsável/aluno ids exist, belong to another profile or are inactive, so the
  -- trigger cannot be used to probe other users. Another school's write is refused
  -- first (nothing about that school's data is touched). Only sessions without
  -- auth.uid() (migration owner, service_role) reach the lookups below.
  IF auth.uid() IS NOT NULL THEN
    IF NEW.tenant_id IS DISTINCT FROM public.current_tenant_id() THEN
      RAISE EXCEPTION 'escrita fora da escola da sessao' USING ERRCODE = '42501';
    END IF;
    IF NOT public.is_staff() THEN
      RAISE EXCEPTION 'gestao ativa da escola requerida' USING ERRCODE = '42501';
    END IF;
  END IF;

  IF TG_OP = 'INSERT' THEN
    -- A link is born active and authored by the session.
    IF NEW.ativo IS DISTINCT FROM true OR NEW.revogado_em IS NOT NULL
       OR NEW.revogado_por IS NOT NULL OR NEW.revogado_motivo IS NOT NULL THEN
      RAISE EXCEPTION 'vinculo deve ser criado ativo e sem dados de revogacao' USING ERRCODE = '23514';
    END IF;
    -- Locks both users (deterministic order) so a concurrent deactivation cannot
    -- slip between the checks and the write.
    PERFORM u.id FROM public.usuarios u
    WHERE u.id IN (NEW.responsavel_id, NEW.aluno_id) ORDER BY u.id FOR SHARE;
    SELECT * INTO v_resp FROM public.usuarios u WHERE u.id = NEW.responsavel_id;
    IF NOT FOUND OR v_resp.tenant_id IS DISTINCT FROM NEW.tenant_id THEN
      RAISE EXCEPTION 'responsavel nao encontrado nesta escola' USING ERRCODE = '23514';
    END IF;
    SELECT * INTO v_aluno FROM public.usuarios u WHERE u.id = NEW.aluno_id;
    IF NOT FOUND OR v_aluno.tenant_id IS DISTINCT FROM NEW.tenant_id THEN
      RAISE EXCEPTION 'aluno nao encontrado nesta escola' USING ERRCODE = '23514';
    END IF;
    IF v_resp.ativo IS NOT TRUE OR v_resp.perfil <> 'responsavel' THEN
      RAISE EXCEPTION 'usuario nao e um responsavel ativo' USING ERRCODE = '23514';
    END IF;
    IF v_aluno.ativo IS NOT TRUE OR v_aluno.perfil <> 'aluno' THEN
      RAISE EXCEPTION 'usuario nao e um aluno ativo' USING ERRCODE = '23514';
    END IF;
    NEW.criado_por := public.current_usuario_id();
    NEW.parentesco := lower(btrim(NEW.parentesco));
    NEW.created_at := now();
    NEW.updated_at := now();
    RETURN NEW;
  END IF;

  -- UPDATE: structure never changes; a revoked link is frozen (history).
  IF NEW.id IS DISTINCT FROM OLD.id OR NEW.tenant_id IS DISTINCT FROM OLD.tenant_id
     OR NEW.responsavel_id IS DISTINCT FROM OLD.responsavel_id
     OR NEW.aluno_id IS DISTINCT FROM OLD.aluno_id
     OR NEW.created_at IS DISTINCT FROM OLD.created_at
     OR NEW.criado_por IS DISTINCT FROM OLD.criado_por THEN
    RAISE EXCEPTION 'campos estruturais do vinculo sao imutaveis' USING ERRCODE = '42501';
  END IF;
  IF OLD.ativo IS NOT TRUE THEN
    RAISE EXCEPTION 'vinculo revogado e imutavel' USING ERRCODE = '23514';
  END IF;
  IF NEW.ativo IS TRUE THEN
    IF NEW.revogado_em IS NOT NULL OR NEW.revogado_por IS NOT NULL OR NEW.revogado_motivo IS NOT NULL THEN
      RAISE EXCEPTION 'vinculo ativo nao aceita dados de revogacao' USING ERRCODE = '23514';
    END IF;
    NEW.parentesco := lower(btrim(NEW.parentesco));
  ELSE
    IF length(v_motivo) < 3 THEN
      RAISE EXCEPTION 'motivo da revogacao obrigatorio (minimo 3 caracteres)' USING ERRCODE = '23514';
    END IF;
    NEW.revogado_motivo := v_motivo;
    NEW.revogado_em := now();
    NEW.revogado_por := public.current_usuario_id();
  END IF;
  NEW.updated_at := now();
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_sc008_guard_vinculo_responsavel
  BEFORE INSERT OR UPDATE ON public.vinculos_responsavel_aluno
  FOR EACH ROW EXECUTE FUNCTION public.sc008_guard_vinculo_responsavel();
-- Trigger function is never callable by application roles (model of 051/053).
REVOKE EXECUTE ON FUNCTION public.sc008_guard_vinculo_responsavel() FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 3. Read-side helpers for the responsável portal (SECURITY DEFINER)
--    They only resolve the caller from the session (current_usuario_id() +
--    current_tenant_id()); they expose a boolean, never a list, so they cannot
--    be used to enumerate other schools or unlinked students.
-- ---------------------------------------------------------------------------
-- Current eligibility of a user of the caller's school (profile + active). SECURITY
-- DEFINER so the check is deterministic (RLS on usuarios never hides the answer from
-- the helper); it only reads usuarios of current_tenant_id() and returns a boolean.
CREATE OR REPLACE FUNCTION public.sc008_usuario_elegivel(p_usuario_id uuid, p_perfil text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT auth.uid() IS NOT NULL AND p_usuario_id IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.usuarios u
    WHERE u.id = p_usuario_id
      AND u.tenant_id = public.current_tenant_id()
      AND u.ativo IS TRUE
      AND u.perfil::text = p_perfil
  );
$$;

-- P1 (reaudit): authorization is continuous, never a snapshot taken at link creation.
-- The link must be active AND, at read time, the titular must still be an active
-- responsável and the student an active aluno, both in the session's school. A
-- responsável converted into professor loses the academic access derived from the old
-- link immediately; a deactivated student is no longer reachable; a revoked link cuts
-- access. Nothing here depends on the browser refreshing its profile.
CREATE OR REPLACE FUNCTION public.responsavel_vinculado(p_aluno_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT auth.uid() IS NOT NULL AND p_aluno_id IS NOT NULL
    AND public.sc008_usuario_elegivel(public.current_usuario_id(), 'responsavel')
    AND public.sc008_usuario_elegivel(p_aluno_id, 'aluno')
    AND EXISTS (
    SELECT 1 FROM public.vinculos_responsavel_aluno v
    WHERE v.responsavel_id = public.current_usuario_id()
      AND v.tenant_id = public.current_tenant_id()
      AND v.aluno_id = p_aluno_id
      AND v.ativo IS TRUE
      AND public.sc008_usuario_elegivel(v.responsavel_id, 'responsavel')
      AND public.sc008_usuario_elegivel(v.aluno_id, 'aluno')
  );
$$;

-- True when a student linked to the caller has an active enrollment in the class
-- (same school). Used to show the attendance register (registros_aula) behind the
-- frequency view, and nothing else.
CREATE OR REPLACE FUNCTION public.responsavel_na_turma(p_turma_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT auth.uid() IS NOT NULL AND p_turma_id IS NOT NULL
    AND public.sc008_usuario_elegivel(public.current_usuario_id(), 'responsavel')
    AND EXISTS (
    SELECT 1
    FROM public.vinculos_responsavel_aluno v
    JOIN public.matriculas m ON m.usuario_id = v.aluno_id AND m.tenant_id = v.tenant_id
    WHERE v.responsavel_id = public.current_usuario_id()
      AND v.tenant_id = public.current_tenant_id()
      AND v.ativo IS TRUE
      AND public.sc008_usuario_elegivel(v.responsavel_id, 'responsavel')
      AND public.sc008_usuario_elegivel(v.aluno_id, 'aluno')
      AND m.turma_id = p_turma_id
      AND m.situacao = 'ativa'
  );
$$;

REVOKE ALL ON FUNCTION public.sc008_usuario_elegivel(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.sc008_usuario_elegivel(uuid, text) TO authenticated;
REVOKE ALL ON FUNCTION public.responsavel_vinculado(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.responsavel_na_turma(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.responsavel_vinculado(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.responsavel_na_turma(uuid) TO authenticated;

-- ---------------------------------------------------------------------------
-- 4. RLS and least-privilege ACL
-- ---------------------------------------------------------------------------
ALTER TABLE public.vinculos_responsavel_aluno ENABLE ROW LEVEL SECURITY;

-- Removes whatever default privileges gave to the application roles, then grants
-- back only what the official flows need. No DELETE: history is preserved.
REVOKE ALL ON TABLE public.vinculos_responsavel_aluno FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT ON TABLE public.vinculos_responsavel_aluno TO authenticated;
-- Column-level UPDATE: only what a revocation or a correction of an active link
-- needs. Revocation data (revogado_por, revogado_em) is trigger-managed.
GRANT UPDATE (parentesco, principal, autorizado_retirar, ativo, revogado_motivo)
  ON TABLE public.vinculos_responsavel_aluno TO authenticated;

-- Management only (gestor/super_admin of the same school): create, consult and
-- revoke links, including the revocation history.
CREATE POLICY vinculos_staff_select ON public.vinculos_responsavel_aluno
  FOR SELECT TO authenticated
  USING (tenant_id = public.current_tenant_id() AND public.is_staff());
CREATE POLICY vinculos_staff_insert ON public.vinculos_responsavel_aluno
  FOR INSERT TO authenticated
  WITH CHECK (tenant_id = public.current_tenant_id() AND public.is_staff());
CREATE POLICY vinculos_staff_update ON public.vinculos_responsavel_aluno
  FOR UPDATE TO authenticated
  USING (tenant_id = public.current_tenant_id() AND public.is_staff())
  WITH CHECK (tenant_id = public.current_tenant_id() AND public.is_staff());
-- The responsável sees the own active links (to know the authorized students) only
-- while still an active responsável of the school; the student sees who follows them
-- only while still an active aluno (P1, same rule as the portal helpers).
CREATE POLICY vinculos_responsavel_select_self ON public.vinculos_responsavel_aluno
  FOR SELECT TO authenticated
  USING (responsavel_id = public.current_usuario_id() AND tenant_id = public.current_tenant_id() AND ativo IS TRUE
         AND public.sc008_usuario_elegivel(responsavel_id, 'responsavel')
         AND public.sc008_usuario_elegivel(aluno_id, 'aluno'));
-- The student sees who is authorized to follow them.
CREATE POLICY vinculos_aluno_select_self ON public.vinculos_responsavel_aluno
  FOR SELECT TO authenticated
  USING (aluno_id = public.current_usuario_id() AND tenant_id = public.current_tenant_id() AND ativo IS TRUE
         AND public.sc008_usuario_elegivel(aluno_id, 'aluno')
         AND public.sc008_usuario_elegivel(responsavel_id, 'responsavel'));

-- Portal read policies (permissive: OR'ed with the existing self/staff policies,
-- which are not modified). Only linked, active students of the same school.
CREATE POLICY matriculas_responsavel_select ON public.matriculas
  FOR SELECT TO authenticated
  USING (tenant_id = public.current_tenant_id() AND public.responsavel_vinculado(usuario_id));
CREATE POLICY presencas_responsavel_select ON public.presencas
  FOR SELECT TO authenticated
  USING (tenant_id = public.current_tenant_id() AND public.responsavel_vinculado(usuario_id));
CREATE POLICY registros_aula_responsavel_select ON public.registros_aula
  FOR SELECT TO authenticated
  USING (tenant_id = public.current_tenant_id() AND public.responsavel_na_turma(turma_id));
CREATE POLICY avaliacao_tentativas_responsavel_select ON public.avaliacao_tentativas
  FOR SELECT TO authenticated
  USING (tenant_id = public.current_tenant_id() AND public.responsavel_vinculado(usuario_id));
CREATE POLICY usuarios_responsavel_select ON public.usuarios
  FOR SELECT TO authenticated
  USING (tenant_id = public.current_tenant_id() AND public.responsavel_vinculado(id));

-- ---------------------------------------------------------------------------
-- 5. Official RPCs (SECURITY INVOKER: RLS above is the authority)
-- ---------------------------------------------------------------------------
-- Creates a responsável (perfil 'responsavel', no login yet) and issues its
-- single-use, 24 h invite with the existing model of migration 039. The token is
-- returned once, to the management that created it; only its sha256 is stored.
CREATE OR REPLACE FUNCTION public.criar_responsavel(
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
    RAISE EXCEPTION 'nome do responsavel invalido' USING ERRCODE = '22023';
  END IF;
  IF v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR length(v_email) > 254 THEN
    RAISE EXCEPTION 'email do responsavel invalido' USING ERRCODE = '22023';
  END IF;
  IF v_cpf IS NOT NULL AND length(v_cpf) <> 11 THEN
    RAISE EXCEPTION 'cpf do responsavel invalido' USING ERRCODE = '22023';
  END IF;
  IF v_telefone IS NOT NULL AND length(v_telefone) NOT BETWEEN 8 AND 20 THEN
    RAISE EXCEPTION 'telefone do responsavel invalido' USING ERRCODE = '22023';
  END IF;
  BEGIN
    INSERT INTO public.usuarios(tenant_id, unidade_id, perfil, nome, email, cpf, telefone, ativo)
    VALUES (v_tenant, p_unidade_id, 'responsavel', v_nome, v_email, v_cpf, v_telefone, true)
    RETURNING id INTO v_id;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'ja existe usuario com este email nesta escola' USING ERRCODE = '23505';
  END;
  v_token := public.criar_convite_vinculo(v_id);
  RETURN jsonb_build_object('responsavel_id', v_id, 'convite', v_token);
END
$$;

CREATE OR REPLACE FUNCTION public.criar_vinculo_responsavel(
  p_responsavel_id uuid, p_aluno_id uuid, p_parentesco text,
  p_principal boolean DEFAULT false, p_autorizado_retirar boolean DEFAULT false
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_tenant uuid;
  v_parentesco text := lower(btrim(coalesce(p_parentesco, '')));
  v_id uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'gestao ativa da escola requerida' USING ERRCODE = '42501';
  END IF;
  v_tenant := public.current_tenant_id();
  IF v_parentesco NOT IN ('pai', 'mae', 'avo', 'avoa', 'tio', 'tia', 'irmao', 'irma', 'padrasto', 'madrasta', 'tutor', 'outro') THEN
    RAISE EXCEPTION 'parentesco invalido' USING ERRCODE = '22023';
  END IF;
  IF p_responsavel_id IS NULL OR p_aluno_id IS NULL OR p_responsavel_id = p_aluno_id THEN
    RAISE EXCEPTION 'responsavel e aluno invalidos' USING ERRCODE = '22023';
  END IF;
  BEGIN
    INSERT INTO public.vinculos_responsavel_aluno(
      tenant_id, responsavel_id, aluno_id, parentesco, principal, autorizado_retirar, ativo)
    VALUES (v_tenant, p_responsavel_id, p_aluno_id, v_parentesco,
            coalesce(p_principal, false), coalesce(p_autorizado_retirar, false), true)
    RETURNING id INTO v_id;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'ja existe vinculo ativo entre este responsavel e este aluno' USING ERRCODE = '23505';
  END;
  RETURN v_id;
END
$$;

-- Correction of an active link (parentesco / flags). Structure and history are
-- not configurable; the guard trigger re-validates.
CREATE OR REPLACE FUNCTION public.atualizar_vinculo_responsavel(
  p_vinculo_id uuid, p_parentesco text, p_principal boolean, p_autorizado_retirar boolean
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_parentesco text := lower(btrim(coalesce(p_parentesco, '')));
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'gestao ativa da escola requerida' USING ERRCODE = '42501';
  END IF;
  IF v_parentesco NOT IN ('pai', 'mae', 'avo', 'avoa', 'tio', 'tia', 'irmao', 'irma', 'padrasto', 'madrasta', 'tutor', 'outro') THEN
    RAISE EXCEPTION 'parentesco invalido' USING ERRCODE = '22023';
  END IF;
  IF p_principal IS NULL OR p_autorizado_retirar IS NULL THEN
    RAISE EXCEPTION 'indicadores do vinculo invalidos' USING ERRCODE = '22023';
  END IF;
  UPDATE public.vinculos_responsavel_aluno
  SET parentesco = v_parentesco, principal = p_principal, autorizado_retirar = p_autorizado_retirar
  WHERE id = p_vinculo_id AND tenant_id = public.current_tenant_id() AND ativo IS TRUE;
  IF NOT FOUND THEN
    IF EXISTS (SELECT 1 FROM public.vinculos_responsavel_aluno
               WHERE id = p_vinculo_id AND tenant_id = public.current_tenant_id()) THEN
      RAISE EXCEPTION 'vinculo ja revogado' USING ERRCODE = '23514';
    END IF;
    RAISE EXCEPTION 'vinculo nao encontrado nesta escola' USING ERRCODE = '23514';
  END IF;
  RETURN true;
END
$$;

-- Revocation: keeps the row (history) and records who, when and why. The
-- responsável loses every portal access to that student immediately (the
-- portal policies read only active links).
CREATE OR REPLACE FUNCTION public.revogar_vinculo_responsavel(p_vinculo_id uuid, p_motivo text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_motivo text := regexp_replace(btrim(coalesce(p_motivo, '')), '\s+', ' ', 'g');
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_staff() THEN
    RAISE EXCEPTION 'gestao ativa da escola requerida' USING ERRCODE = '42501';
  END IF;
  IF length(v_motivo) NOT BETWEEN 3 AND 500 THEN
    RAISE EXCEPTION 'motivo da revogacao invalido' USING ERRCODE = '22023';
  END IF;
  UPDATE public.vinculos_responsavel_aluno
  SET ativo = false, revogado_motivo = v_motivo
  WHERE id = p_vinculo_id AND tenant_id = public.current_tenant_id() AND ativo IS TRUE;
  IF NOT FOUND THEN
    IF EXISTS (SELECT 1 FROM public.vinculos_responsavel_aluno
               WHERE id = p_vinculo_id AND tenant_id = public.current_tenant_id()) THEN
      RAISE EXCEPTION 'vinculo ja revogado' USING ERRCODE = '23514';
    END IF;
    RAISE EXCEPTION 'vinculo nao encontrado nesta escola' USING ERRCODE = '23514';
  END IF;
  RETURN true;
END
$$;

REVOKE ALL ON FUNCTION public.criar_responsavel(text, text, text, text, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.criar_vinculo_responsavel(uuid, uuid, text, boolean, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.atualizar_vinculo_responsavel(uuid, text, boolean, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.revogar_vinculo_responsavel(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.criar_responsavel(text, text, text, text, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.criar_vinculo_responsavel(uuid, uuid, text, boolean, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.atualizar_vinculo_responsavel(uuid, text, boolean, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.revogar_vinculo_responsavel(uuid, text) TO authenticated;

-- ---------------------------------------------------------------------------
-- 6. Postconditions (any violation aborts and rolls back the migration)
-- ---------------------------------------------------------------------------
DO $postconditions$
DECLARE
  v_open text;
BEGIN
  IF NOT (SELECT relrowsecurity FROM pg_catalog.pg_class WHERE oid = 'public.vinculos_responsavel_aluno'::regclass) THEN
    RAISE EXCEPTION 'KORA 054 POSTCONDITION: RLS disabled on SC-008 table' USING ERRCODE = '42501';
  END IF;

  -- P1: anon (and every role anon can reach) has no table privilege at all.
  SELECT string_agg(format('%s:%s:%s', actor.rolname, 'vinculos_responsavel_aluno', priv), ', ') INTO v_open
  FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) AS priv
  CROSS JOIN pg_catalog.pg_roles actor
  WHERE (actor.rolname = 'anon' OR pg_catalog.pg_has_role('anon', actor.oid, 'MEMBER'))
    AND (pg_catalog.has_table_privilege(actor.oid, 'public.vinculos_responsavel_aluno', priv)
      OR (priv IN ('SELECT', 'INSERT', 'UPDATE', 'REFERENCES')
          AND pg_catalog.has_any_column_privilege(actor.oid, 'public.vinculos_responsavel_aluno', priv)));
  IF v_open IS NOT NULL THEN
    RAISE EXCEPTION 'KORA 054 POSTCONDITION: anon privilege open: %', v_open USING ERRCODE = '42501';
  END IF;

  -- P2: authenticated has exactly SELECT+INSERT (table level) and column-level UPDATE on
  -- (parentesco, principal, autorizado_retirar, ativo, revogado_motivo).
  SELECT string_agg(priv, ', ') INTO v_open
  FROM unnest(ARRAY['UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) AS priv
  WHERE pg_catalog.has_table_privilege('authenticated', 'public.vinculos_responsavel_aluno', priv);
  IF v_open IS NOT NULL
     OR NOT pg_catalog.has_table_privilege('authenticated', 'public.vinculos_responsavel_aluno', 'SELECT')
     OR NOT pg_catalog.has_table_privilege('authenticated', 'public.vinculos_responsavel_aluno', 'INSERT')
     OR (SELECT array_agg(a.attname::text ORDER BY a.attname) FROM pg_catalog.pg_attribute a
         WHERE a.attrelid = 'public.vinculos_responsavel_aluno'::regclass AND a.attnum > 0 AND NOT a.attisdropped
           AND pg_catalog.has_column_privilege('authenticated', 'public.vinculos_responsavel_aluno', a.attname, 'UPDATE'))
        IS DISTINCT FROM ARRAY['ativo', 'autorizado_retirar', 'parentesco', 'principal', 'revogado_motivo'] THEN
    RAISE EXCEPTION 'KORA 054 POSTCONDITION: authenticated ACL differs from SELECT/INSERT + configurable column UPDATE: %',
      coalesce(v_open, 'column/table grant mismatch') USING ERRCODE = '42501';
  END IF;

  -- P3: RPCs are SECURITY INVOKER, not executable by anon/PUBLIC, executable by authenticated.
  SELECT string_agg(f::text, ', ') INTO v_open
  FROM unnest(ARRAY[
    'public.criar_responsavel(text,text,text,text,uuid)'::regprocedure,
    'public.criar_vinculo_responsavel(uuid,uuid,text,boolean,boolean)'::regprocedure,
    'public.atualizar_vinculo_responsavel(uuid,text,boolean,boolean)'::regprocedure,
    'public.revogar_vinculo_responsavel(uuid,text)'::regprocedure]) AS f
  WHERE (SELECT prosecdef FROM pg_catalog.pg_proc WHERE oid = f)
     OR pg_catalog.has_function_privilege('anon', f, 'EXECUTE')
     OR NOT pg_catalog.has_function_privilege('authenticated', f, 'EXECUTE')
     OR EXISTS (SELECT 1 FROM pg_catalog.pg_proc p CROSS JOIN LATERAL pg_catalog.aclexplode(coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))) x
                WHERE p.oid = f AND x.grantee = 0);
  IF v_open IS NOT NULL THEN
    RAISE EXCEPTION 'KORA 054 POSTCONDITION: RPC security/ACL mismatch: %', v_open USING ERRCODE = '42501';
  END IF;

  -- P4: portal helpers are SECURITY DEFINER, not executable by anon/PUBLIC, executable
  -- by authenticated (the policies run as the session role).
  SELECT string_agg(f::text, ', ') INTO v_open
  FROM unnest(ARRAY[
    'public.responsavel_vinculado(uuid)'::regprocedure,
    'public.responsavel_na_turma(uuid)'::regprocedure,
    'public.sc008_usuario_elegivel(uuid,text)'::regprocedure]) AS f
  WHERE NOT (SELECT prosecdef FROM pg_catalog.pg_proc WHERE oid = f)
     OR pg_catalog.has_function_privilege('anon', f, 'EXECUTE')
     OR NOT pg_catalog.has_function_privilege('authenticated', f, 'EXECUTE')
     OR EXISTS (SELECT 1 FROM pg_catalog.pg_proc p CROSS JOIN LATERAL pg_catalog.aclexplode(coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))) x
                WHERE p.oid = f AND x.grantee = 0);
  IF v_open IS NOT NULL THEN
    RAISE EXCEPTION 'KORA 054 POSTCONDITION: portal helper security/ACL mismatch: %', v_open USING ERRCODE = '42501';
  END IF;

  -- P5: the integrity trigger function is not executable by any application role.
  SELECT string_agg(format('%s:%s', r, 'sc008_guard_vinculo_responsavel()'), ', ') INTO v_open
  FROM unnest(ARRAY['anon', 'authenticated', 'service_role']) AS r
  WHERE to_regrole(r) IS NOT NULL
    AND pg_catalog.has_function_privilege(r, 'public.sc008_guard_vinculo_responsavel()'::regprocedure, 'EXECUTE');
  IF v_open IS NOT NULL THEN
    RAISE EXCEPTION 'KORA 054 POSTCONDITION: trigger function executable: %', v_open USING ERRCODE = '42501';
  END IF;

  -- P6: no link exists at creation time (nothing was backfilled or invented).
  IF EXISTS (SELECT 1 FROM public.vinculos_responsavel_aluno) THEN
    RAISE EXCEPTION 'KORA 054 POSTCONDITION: unexpected rows in vinculos_responsavel_aluno' USING ERRCODE = '23514';
  END IF;

  -- P7 (reaudit P1): continuous authorization is wired into the read side. Both portal
  -- helpers and both self policies must check the CURRENT eligibility of the two ends
  -- (responsável and aluno) of the link, not just its existence.
  SELECT string_agg(nome, ', ') INTO v_open FROM (
    SELECT 'responsavel_vinculado' AS nome
    WHERE pg_get_functiondef('public.responsavel_vinculado(uuid)'::regprocedure) NOT LIKE '%sc008_usuario_elegivel(public.current_usuario_id(), ''responsavel'')%'
       OR pg_get_functiondef('public.responsavel_vinculado(uuid)'::regprocedure) NOT LIKE '%sc008_usuario_elegivel(p_aluno_id, ''aluno'')%'
       OR pg_get_functiondef('public.responsavel_vinculado(uuid)'::regprocedure) NOT LIKE '%sc008_usuario_elegivel(v.responsavel_id, ''responsavel'')%'
       OR pg_get_functiondef('public.responsavel_vinculado(uuid)'::regprocedure) NOT LIKE '%sc008_usuario_elegivel(v.aluno_id, ''aluno'')%'
    UNION ALL
    SELECT 'responsavel_na_turma'
    WHERE pg_get_functiondef('public.responsavel_na_turma(uuid)'::regprocedure) NOT LIKE '%sc008_usuario_elegivel(public.current_usuario_id(), ''responsavel'')%'
       OR pg_get_functiondef('public.responsavel_na_turma(uuid)'::regprocedure) NOT LIKE '%sc008_usuario_elegivel(v.responsavel_id, ''responsavel'')%'
       OR pg_get_functiondef('public.responsavel_na_turma(uuid)'::regprocedure) NOT LIKE '%sc008_usuario_elegivel(v.aluno_id, ''aluno'')%'
    UNION ALL
    SELECT p.polname::text
    FROM pg_catalog.pg_policy p
    WHERE p.polrelid = 'public.vinculos_responsavel_aluno'::regclass
      AND p.polname IN ('vinculos_responsavel_select_self', 'vinculos_aluno_select_self')
      AND (pg_get_expr(p.polqual, p.polrelid) NOT LIKE '%sc008_usuario_elegivel(responsavel_id%'
           OR pg_get_expr(p.polqual, p.polrelid) NOT LIKE '%sc008_usuario_elegivel(aluno_id%'
           OR p.polcmd <> 'r')
    UNION ALL
    SELECT 'vinculos_*_self policies'
    WHERE (SELECT count(*) FROM pg_catalog.pg_policy p
            WHERE p.polrelid = 'public.vinculos_responsavel_aluno'::regclass
              AND p.polname IN ('vinculos_responsavel_select_self', 'vinculos_aluno_select_self')) <> 2
  ) x;
  IF v_open IS NOT NULL THEN
    RAISE EXCEPTION 'KORA 054 POSTCONDITION: continuous authorization missing in: %', v_open USING ERRCODE = '42501';
  END IF;
END
$postconditions$;

COMMIT;
