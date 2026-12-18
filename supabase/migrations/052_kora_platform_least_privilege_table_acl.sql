-- KORA LEARN — Migration 052: least-privilege table ACL for anon/authenticated
-- Resolves R54 #61 (Payments ACL) and #62 (Platform ACL).
--
-- Forward-only. Historical migrations 001–051 remain unchanged. Idempotent:
-- re-running it is a no-op. No row is read, written or deleted.
--
-- Scope (and nothing else):
--   * TRUNCATE, TRIGGER and REFERENCES on every relation of schema public
--     (tables, partitioned tables, views, materialized views, foreign tables)
--     are revoked from PUBLIC, anon and authenticated. Migration 049 did this
--     for the 18 School Core tables only; this closes Payments, Platform and
--     every other public relation, current and future.
--   * Default privileges for future tables: the same three privileges are
--     removed from PUBLIC/anon/authenticated in every pg_default_acl entry
--     (schema public or global) whose owner role the migration actor may
--     alter. The migration actor's own entries are mandatory (fail closed).
--
-- Not touched: SELECT/INSERT/UPDATE/DELETE, EXECUTE, sequences, RLS policies,
-- service_role, table owners, role memberships and SECURITY DEFINER functions.
-- No application path uses these privileges as anon/authenticated: PostgREST
-- exposes no TRUNCATE, and anon/authenticated have no CREATE on public.
--
-- Postconditions (any violation aborts the migration and rolls it back):
--   P1  no public relation grants TRUNCATE/TRIGGER/REFERENCES to anon or
--       authenticated, directly, via PUBLIC, via inherited membership, or to
--       any role they can reach with SET ROLE (MEMBER);
--   P2  the migration actor's default ACL no longer gives those privileges to
--       PUBLIC/anon/authenticated for future tables in public.
-- Default-ACL owners the actor cannot alter (for example the platform-owned
-- supabase_admin entry on hosted Supabase) are reported with a WARNING and
-- remain a documented residual: application migrations never create objects
-- as those roles, and P1 still covers every relation that exists.

DO $acl052$
DECLARE
  v_rel regclass;
  v_def record;
  v_open text;
  v_skipped text := '';
BEGIN
  IF to_regrole('anon') IS NULL OR to_regrole('authenticated') IS NULL THEN
    RAISE EXCEPTION 'KORA 052: roles anon/authenticated are required'
      USING ERRCODE = '42704';
  END IF;

  -- 1. Existing relations in public.
  FOR v_rel IN
    SELECT c.oid::regclass
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p', 'v', 'm', 'f')
    ORDER BY c.oid
  LOOP
    EXECUTE format(
      'REVOKE TRUNCATE, TRIGGER, REFERENCES ON TABLE %s FROM PUBLIC, anon, authenticated',
      v_rel
    );
  END LOOP;

  -- 2. Default privileges for future tables (schema public and global).
  -- A per-schema REVOKE cannot cancel a global grant, so global entries are
  -- altered globally.
  FOR v_def IN
    SELECT d.defaclrole::regrole AS owner_role, d.defaclnamespace = 0 AS is_global
    FROM pg_catalog.pg_default_acl d
    WHERE d.defaclobjtype = 'r'
      AND (d.defaclnamespace = 0 OR d.defaclnamespace = 'public'::regnamespace)
      AND EXISTS (
        SELECT 1 FROM pg_catalog.aclexplode(d.defaclacl) a
        WHERE a.grantee IN (0, 'anon'::regrole, 'authenticated'::regrole)
          AND a.privilege_type IN ('TRUNCATE', 'TRIGGER', 'REFERENCES')
      )
    ORDER BY d.defaclrole, d.defaclnamespace
  LOOP
    BEGIN
      EXECUTE format(
        'ALTER DEFAULT PRIVILEGES FOR ROLE %s %s REVOKE TRUNCATE, TRIGGER, REFERENCES ON TABLES FROM PUBLIC, anon, authenticated',
        v_def.owner_role,
        CASE WHEN v_def.is_global THEN '' ELSE 'IN SCHEMA public' END
      );
    EXCEPTION WHEN insufficient_privilege THEN
      v_skipped := v_skipped || format(' %s(%s)', v_def.owner_role,
        CASE WHEN v_def.is_global THEN 'global' ELSE 'public' END);
    END;
  END LOOP;

  -- P1: effective privileges on every existing public relation.
  SELECT string_agg(format('%s:%s:%s', actor.rolname, c.oid::regclass, p.priv), ', '
                    ORDER BY actor.rolname, c.oid::regclass::text, p.priv)
  INTO v_open
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  CROSS JOIN (VALUES ('TRUNCATE'), ('TRIGGER'), ('REFERENCES')) AS p(priv)
  CROSS JOIN pg_catalog.pg_roles actor
  WHERE n.nspname = 'public'
    AND c.relkind IN ('r', 'p', 'v', 'm', 'f')
    AND (
      actor.rolname IN ('anon', 'authenticated')
      OR pg_catalog.pg_has_role('anon', actor.oid, 'MEMBER')
      OR pg_catalog.pg_has_role('authenticated', actor.oid, 'MEMBER')
    )
    AND pg_catalog.has_table_privilege(actor.oid, c.oid, p.priv);
  IF v_open IS NOT NULL THEN
    RAISE EXCEPTION 'KORA 052 P1 FAIL: least-privilege table ACL still open: %',
      left(v_open, 2000)
      USING ERRCODE = '42501';
  END IF;

  -- P2: the migration actor's own default ACL for future public tables.
  SELECT string_agg(format('%s:%s:%s',
           CASE WHEN d.defaclnamespace = 0 THEN 'global' ELSE 'public' END,
           CASE WHEN a.grantee = 0 THEN 'PUBLIC' ELSE a.grantee::regrole::text END,
           a.privilege_type), ', ')
  INTO v_open
  FROM pg_catalog.pg_default_acl d
  CROSS JOIN LATERAL pg_catalog.aclexplode(d.defaclacl) a
  WHERE d.defaclobjtype = 'r'
    AND d.defaclrole = current_user::regrole
    AND (d.defaclnamespace = 0 OR d.defaclnamespace = 'public'::regnamespace)
    AND a.grantee IN (0, 'anon'::regrole, 'authenticated'::regrole)
    AND a.privilege_type IN ('TRUNCATE', 'TRIGGER', 'REFERENCES');
  IF v_open IS NOT NULL THEN
    RAISE EXCEPTION 'KORA 052 P2 FAIL: migration actor % default ACL still open: %',
      current_user, v_open
      USING ERRCODE = '42501';
  END IF;

  IF v_skipped <> '' THEN
    RAISE WARNING 'KORA 052: default ACL not alterable by % (platform-owned residual):%',
      current_user, v_skipped;
  END IF;
END
$acl052$;
