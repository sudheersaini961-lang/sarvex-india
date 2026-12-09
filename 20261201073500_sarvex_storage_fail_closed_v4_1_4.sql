-- ============================================================================
-- SARVEX INDIA: FORWARD-ONLY FAIL-CLOSED STORAGE POLICY ENFORCEMENT (V4.1.4)
-- Unique chronological migration ID: 20261201073500
-- Applies idempotently atop V4 + V4.1 + V4.1.1 + V4.1.2 + V4.1.3 without
-- modifying any protected V3, V4, V4.1, V4.1.1, or V4.1.2 baseline file.
--
-- Purpose:
--   Closes the fail-open warning-only gap in V4.1.2 when storage.objects exists:
--   1. If storage.objects exists and pg_class.relrowsecurity is FALSE, fail
--      closed (RAISE EXCEPTION SQLSTATE 42501) without altering table ownership
--      or bypassing RLS ownership with ALTER TABLE.
--   2. Verify hardened public.can_write_marketplace_storage_object(TEXT)
--      exists with SECURITY DEFINER, returns BOOLEAN, and rejects unknown
--      buckets.
--   3. Attempt atomic installation/verification of all 3 AS RESTRICTIVE
--      TO authenticated write-freeze policies on storage.objects. Any
--      insufficient_privilege (42501) or missing policy condition aborts and
--      rolls back the transaction fail-closed.
--   4. Preserves all 10 existing V4 PERMISSIVE Storage policies untouched.
--   5. Does NOT alter sarvex_internal.marketplace_runtime_controls (remains FALSE).
-- ============================================================================

BEGIN;

DO $v4_1_4_storage_fail_closed$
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

  -- 3. Verify hardened storage write-freeze helper exists with expected properties
  v_helper_oid := pg_catalog.to_regprocedure('public.can_write_marketplace_storage_object(text)');
  IF v_helper_oid IS NULL THEN
    RAISE EXCEPTION 'MISSING_STORAGE_HELPER: public.can_write_marketplace_storage_object(TEXT) does not exist. Aborting fail-closed.'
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

  -- 4. Inspect whether all 3 exact AS RESTRICTIVE policies already exist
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
        AND COALESCE(p.with_check, '') ~ 'can_write_marketplace_storage_object\(bucket_id\)'
      )
      OR (
        p.policyname = 'SARVEX write freeze and active shop guard (UPDATE)'
        AND p.cmd = 'UPDATE'
        AND COALESCE(p.qual, '') ~ 'can_write_marketplace_storage_object\(bucket_id\)'
        AND COALESCE(p.with_check, '') ~ 'can_write_marketplace_storage_object\(bucket_id\)'
      )
      OR (
        p.policyname = 'SARVEX write freeze and active shop guard (DELETE)'
        AND p.cmd = 'DELETE'
        AND COALESCE(p.qual, '') ~ 'can_write_marketplace_storage_object\(bucket_id\)'
      )
    );

  -- 5. Install or refresh all 3 AS RESTRICTIVE policies atomically when owned or incomplete.
  --    Fail CLOSED (42501) on insufficient_privilege instead of warning-and-continuing.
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
        RAISE EXCEPTION 'STORAGE_FREEZE_POLICY_INSTALL_FAILED: Insufficient privilege (SQLSTATE %) while attempting atomic installation of SARVEX Storage RESTRICTIVE policies on storage.objects (owner="%", current_user="%", detail="%"). Failing closed; no partial Storage state committed.',
          v_sqlstate, COALESCE(v_storage_owner, 'unknown'), current_user, v_err_msg
          USING ERRCODE = '42501';
    END;
  END IF;

  -- 6. Final fail-closed verification that all 3 AS RESTRICTIVE policies are active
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
        AND COALESCE(p.with_check, '') ~ 'can_write_marketplace_storage_object\(bucket_id\)'
      )
      OR (
        p.policyname = 'SARVEX write freeze and active shop guard (UPDATE)'
        AND p.cmd = 'UPDATE'
        AND COALESCE(p.qual, '') ~ 'can_write_marketplace_storage_object\(bucket_id\)'
        AND COALESCE(p.with_check, '') ~ 'can_write_marketplace_storage_object\(bucket_id\)'
      )
      OR (
        p.policyname = 'SARVEX write freeze and active shop guard (DELETE)'
        AND p.cmd = 'DELETE'
        AND COALESCE(p.qual, '') ~ 'can_write_marketplace_storage_object\(bucket_id\)'
      )
    );

  IF v_valid_policy_count <> 3 THEN
    RAISE EXCEPTION 'STORAGE_FREEZE_POLICY_MISSING: Expected 3 active AS RESTRICTIVE SARVEX policies on storage.objects, found %. Failing closed.',
      v_valid_policy_count
      USING ERRCODE = '42501';
  END IF;

  RAISE NOTICE 'VERIFIED_STORAGE_FREEZE_FAIL_CLOSED: storage.objects has relrowsecurity=TRUE and all 3 AS RESTRICTIVE SARVEX policies active (owner="%", current_user="%").',
    COALESCE(v_storage_owner, 'unknown'), current_user;
END $v4_1_4_storage_fail_closed$;

COMMIT;
