-- ============================================================================
-- SARVEX INDIA: FORWARD-ONLY STRICT STORAGE EXPRESSION & FAIL-CLOSED HARDENING (V4.1.5)
-- Unique chronological migration ID: 20261201080000
-- Applies idempotently atop V4 + V4.1 + V4.1.1 + V4.1.2 + V4.1.3 + V4.1.4
-- without modifying any protected V3, V4, V4.1, V4.1.1, V4.1.2, V4.1.3, or V4.1.4 file.
--
-- Purpose:
--   Closes the unanchored substring regex gap in V4.1.4 policy verification:
--   1. Rejects any unsafe or wrapped Storage policy expression (e.g.
--      "TRUE OR public.can_write_marketplace_storage_object(bucket_id)") by
--      matching exact normalized policy expressions, exact command, exact
--      role ARRAY['authenticated'], AS RESTRICTIVE, and NULL unused clauses
--      (qual IS NULL on INSERT, with_check IS NULL on DELETE).
--   2. Verifies no non-public shadow function named
--      can_write_marketplace_storage_object exists in pg_catalog.pg_proc.
--   3. Preserves all V4.1.4 fail-closed invariants:
--      - If storage.objects exists and relrowsecurity = FALSE -> RAISE 42501.
--      - Atomically reinstalls all 3 AS RESTRICTIVE policies if incomplete,
--        tampered, or owned by current_user; insufficient_privilege (42501)
--        fails closed without partial state.
--      - Zero ALTER TABLE / OWNER TO / GRANT / REVOKE / WHEN OTHERS.
--      - Preserves all 10 existing V4 PERMISSIVE Storage policies.
--      - Leaves marketplace_runtime_controls untouched (remains FALSE).
-- ============================================================================

BEGIN;

DO $v4_1_5_storage_hardening$
DECLARE
  v_storage_objects_exists BOOLEAN := FALSE;
  v_rls_enabled            BOOLEAN := FALSE;
  v_storage_owner          TEXT;
  v_helper_oid             OID;
  v_helper_valid           BOOLEAN := FALSE;
  v_valid_policy_count     INTEGER := 0;
  v_sqlstate               TEXT;
  v_err_msg                TEXT;
BEGIN
  -- 1. Verify schema "storage" and table storage.objects existence
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_namespace
    WHERE nspname = 'storage'
  ) THEN
    RAISE WARNING 'SKIPPED_STORAGE_CHECK: schema "storage" does not exist; storage.objects enforcement skipped.';
    RETURN;
  END IF;

  SELECT
    TRUE,
    COALESCE(c.relrowsecurity, FALSE),
    pg_catalog.pg_get_userbyid(c.relowner)
  INTO v_storage_objects_exists, v_rls_enabled, v_storage_owner
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'storage'
    AND c.relname = 'objects'
    AND c.relkind IN ('r', 'p');

  IF NOT COALESCE(v_storage_objects_exists, FALSE) THEN
    RAISE WARNING 'SKIPPED_STORAGE_CHECK: table storage.objects does not exist; storage.objects enforcement skipped.';
    RETURN;
  END IF;

  -- 2. Fail CLOSED if storage.objects exists with Row-Level Security disabled
  IF NOT COALESCE(v_rls_enabled, FALSE) THEN
    RAISE EXCEPTION 'CRITICAL_STORAGE_RLS_DISABLED: Row-Level Security (pg_class.relrowsecurity = FALSE) is DISABLED on storage.objects (owner="%"). Aborting fail-closed without altering table ownership or RLS settings.',
      COALESCE(v_storage_owner, 'unknown')
      USING ERRCODE = '42501';
  END IF;

  -- 3. Verify hardened storage write-freeze helper in public and block schema shadows
  v_helper_oid := pg_catalog.to_regprocedure('public.can_write_marketplace_storage_object(text)');
  IF v_helper_oid IS NULL THEN
    RAISE EXCEPTION 'MISSING_STORAGE_HELPER: public.can_write_marketplace_storage_object(TEXT) does not exist. Aborting fail-closed.'
      USING ERRCODE = '42501';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_catalog.pg_proc pr
    JOIN pg_catalog.pg_namespace ns ON ns.oid = pr.pronamespace
    WHERE pr.proname = 'can_write_marketplace_storage_object'
      AND (ns.nspname <> 'public' OR pr.oid <> v_helper_oid)
  ) THEN
    RAISE EXCEPTION 'STORAGE_HELPER_SHADOW_DETECTED: Unexpected shadow or overload of can_write_marketplace_storage_object detected. Aborting fail-closed.'
      USING ERRCODE = '42501';
  END IF;

  SELECT (
    p.pronamespace = 'public'::regnamespace
    AND p.proname = 'can_write_marketplace_storage_object'
    AND p.pronargs = 1
    AND p.proargtypes[0] = 'text'::regtype
    AND p.prorettype = 'boolean'::regtype
    AND NOT p.proretset
    AND p.prosecdef
  )
  INTO v_helper_valid
  FROM pg_catalog.pg_proc p
  WHERE p.oid = v_helper_oid;

  IF NOT COALESCE(v_helper_valid, FALSE) THEN
    RAISE EXCEPTION 'MISSING_STORAGE_HELPER: public.can_write_marketplace_storage_object(TEXT) has unexpected signature or security attributes. Aborting fail-closed.'
      USING ERRCODE = '42501';
  END IF;

  IF public.can_write_marketplace_storage_object('unknown-bucket') IS DISTINCT FROM FALSE
     OR public.can_write_marketplace_storage_object(NULL) IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'STORAGE_HELPER_ALLOWLIST_ERROR: public.can_write_marketplace_storage_object must return FALSE for NULL and unknown buckets. Aborting fail-closed.'
      USING ERRCODE = '42501';
  END IF;

  -- 4. Strictly verify all 3 AS RESTRICTIVE policies (no unanchored substring regex)
  SELECT count(*)
  INTO v_valid_policy_count
  FROM pg_catalog.pg_policies p
  WHERE p.schemaname = 'storage'
    AND p.tablename = 'objects'
    AND p.permissive = 'RESTRICTIVE'
    AND p.roles = ARRAY['authenticated']::name[]
    AND (
      (
        p.policyname = 'SARVEX write freeze and active shop guard (INSERT)'
        AND p.cmd = 'INSERT'
        AND p.qual IS NULL
        AND regexp_replace(lower(btrim(COALESCE(p.with_check, ''))), '\s+', '', 'g') IN (
          'can_write_marketplace_storage_object(bucket_id)',
          'public.can_write_marketplace_storage_object(bucket_id)',
          '(can_write_marketplace_storage_object(bucket_id))',
          '(public.can_write_marketplace_storage_object(bucket_id))'
        )
      )
      OR (
        p.policyname = 'SARVEX write freeze and active shop guard (UPDATE)'
        AND p.cmd = 'UPDATE'
        AND regexp_replace(lower(btrim(COALESCE(p.qual, ''))), '\s+', '', 'g') IN (
          'can_write_marketplace_storage_object(bucket_id)',
          'public.can_write_marketplace_storage_object(bucket_id)',
          '(can_write_marketplace_storage_object(bucket_id))',
          '(public.can_write_marketplace_storage_object(bucket_id))'
        )
        AND regexp_replace(lower(btrim(COALESCE(p.with_check, ''))), '\s+', '', 'g') IN (
          'can_write_marketplace_storage_object(bucket_id)',
          'public.can_write_marketplace_storage_object(bucket_id)',
          '(can_write_marketplace_storage_object(bucket_id))',
          '(public.can_write_marketplace_storage_object(bucket_id))'
        )
      )
      OR (
        p.policyname = 'SARVEX write freeze and active shop guard (DELETE)'
        AND p.cmd = 'DELETE'
        AND regexp_replace(lower(btrim(COALESCE(p.qual, ''))), '\s+', '', 'g') IN (
          'can_write_marketplace_storage_object(bucket_id)',
          'public.can_write_marketplace_storage_object(bucket_id)',
          '(can_write_marketplace_storage_object(bucket_id))',
          '(public.can_write_marketplace_storage_object(bucket_id))'
        )
        AND p.with_check IS NULL
      )
    );

  -- 5. Atomically reinstall all 3 AS RESTRICTIVE policies if owned by current_user or if any
  --    policy is missing/tampered (including unsafe expressions like TRUE OR ...).
  --    Fail CLOSED (42501) on insufficient_privilege.
  IF COALESCE(v_storage_owner, '') = current_user OR v_valid_policy_count <> 3 THEN
    BEGIN
      DROP POLICY IF EXISTS "SARVEX write freeze and active shop guard (INSERT)" ON storage.objects;
      CREATE POLICY "SARVEX write freeze and active shop guard (INSERT)"
        ON storage.objects
        AS RESTRICTIVE
        FOR INSERT
        TO authenticated
        WITH CHECK (public.can_write_marketplace_storage_object(bucket_id));

      DROP POLICY IF EXISTS "SARVEX write freeze and active shop guard (UPDATE)" ON storage.objects;
      CREATE POLICY "SARVEX write freeze and active shop guard (UPDATE)"
        ON storage.objects
        AS RESTRICTIVE
        FOR UPDATE
        TO authenticated
        USING (public.can_write_marketplace_storage_object(bucket_id))
        WITH CHECK (public.can_write_marketplace_storage_object(bucket_id));

      DROP POLICY IF EXISTS "SARVEX write freeze and active shop guard (DELETE)" ON storage.objects;
      CREATE POLICY "SARVEX write freeze and active shop guard (DELETE)"
        ON storage.objects
        AS RESTRICTIVE
        FOR DELETE
        TO authenticated
        USING (public.can_write_marketplace_storage_object(bucket_id));
    EXCEPTION
      WHEN insufficient_privilege THEN
        GET STACKED DIAGNOSTICS
          v_sqlstate = RETURNED_SQLSTATE,
          v_err_msg  = MESSAGE_TEXT;
        RAISE EXCEPTION 'STORAGE_FREEZE_POLICY_INSTALL_FAILED: Insufficient privilege (SQLSTATE %) while attempting atomic installation of strict SARVEX Storage RESTRICTIVE policies on storage.objects (owner="%", current_user="%", detail="%"). Failing closed; no partial Storage state committed.',
          v_sqlstate, COALESCE(v_storage_owner, 'unknown'), current_user, v_err_msg
          USING ERRCODE = '42501';
    END;
  END IF;

  -- 6. Final fail-closed strict verification of all 3 AS RESTRICTIVE policies
  SELECT count(*)
  INTO v_valid_policy_count
  FROM pg_catalog.pg_policies p
  WHERE p.schemaname = 'storage'
    AND p.tablename = 'objects'
    AND p.permissive = 'RESTRICTIVE'
    AND p.roles = ARRAY['authenticated']::name[]
    AND (
      (
        p.policyname = 'SARVEX write freeze and active shop guard (INSERT)'
        AND p.cmd = 'INSERT'
        AND p.qual IS NULL
        AND regexp_replace(lower(btrim(COALESCE(p.with_check, ''))), '\s+', '', 'g') IN (
          'can_write_marketplace_storage_object(bucket_id)',
          'public.can_write_marketplace_storage_object(bucket_id)',
          '(can_write_marketplace_storage_object(bucket_id))',
          '(public.can_write_marketplace_storage_object(bucket_id))'
        )
      )
      OR (
        p.policyname = 'SARVEX write freeze and active shop guard (UPDATE)'
        AND p.cmd = 'UPDATE'
        AND regexp_replace(lower(btrim(COALESCE(p.qual, ''))), '\s+', '', 'g') IN (
          'can_write_marketplace_storage_object(bucket_id)',
          'public.can_write_marketplace_storage_object(bucket_id)',
          '(can_write_marketplace_storage_object(bucket_id))',
          '(public.can_write_marketplace_storage_object(bucket_id))'
        )
        AND regexp_replace(lower(btrim(COALESCE(p.with_check, ''))), '\s+', '', 'g') IN (
          'can_write_marketplace_storage_object(bucket_id)',
          'public.can_write_marketplace_storage_object(bucket_id)',
          '(can_write_marketplace_storage_object(bucket_id))',
          '(public.can_write_marketplace_storage_object(bucket_id))'
        )
      )
      OR (
        p.policyname = 'SARVEX write freeze and active shop guard (DELETE)'
        AND p.cmd = 'DELETE'
        AND regexp_replace(lower(btrim(COALESCE(p.qual, ''))), '\s+', '', 'g') IN (
          'can_write_marketplace_storage_object(bucket_id)',
          'public.can_write_marketplace_storage_object(bucket_id)',
          '(can_write_marketplace_storage_object(bucket_id))',
          '(public.can_write_marketplace_storage_object(bucket_id))'
        )
        AND p.with_check IS NULL
      )
    );

  IF v_valid_policy_count <> 3 THEN
    RAISE EXCEPTION 'STORAGE_FREEZE_POLICY_MISSING: Expected 3 exact AS RESTRICTIVE SARVEX policies on storage.objects, found %. Failing closed.',
      v_valid_policy_count
      USING ERRCODE = '42501';
  END IF;

  RAISE NOTICE 'VERIFIED_STORAGE_FREEZE_STRICT_FAIL_CLOSED: storage.objects has relrowsecurity=TRUE and all 3 exact AS RESTRICTIVE SARVEX policies verified (owner="%", current_user="%").',
    COALESCE(v_storage_owner, 'unknown'), current_user;
END $v4_1_5_storage_hardening$;

COMMIT;
