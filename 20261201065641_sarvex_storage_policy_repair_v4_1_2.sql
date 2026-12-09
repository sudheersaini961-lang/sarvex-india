-- ============================================================================
-- SARVEX INDIA: FORWARD-ONLY STORAGE POLICY REPAIR MIGRATION (V4.1.2)
-- Unique chronological migration ID: 20261201065641
-- Applies idempotently atop V4 + V4.1 + V4.1.1 without modifying any
-- immutable V3, V4, V4.1, or V4.1.1 baseline file.
--
-- Purpose:
--   Repairs the false-negative ownership pre-check in V4.1.1 lines 436-444,
--   which skipped Storage RESTRICTIVE policy creation when executed as
--   hosted Supabase's "postgres" role (because storage.objects is owned by
--   supabase_storage_admin while policy DDL is delegated separately).
--
-- Safety invariants:
--   - Does NOT modify table ownership, grant roles, or alter table structure.
--   - Does NOT run ALTER TABLE ... ENABLE ROW LEVEL SECURITY as non-owner.
--   - Does NOT drop, alter, or weaken any V4 PERMISSIVE storage policies.
--   - Attempts all 3 AS RESTRICTIVE TO authenticated policies atomically in a
--     single PL/pgSQL sub-block catching ONLY insufficient_privilege (42501).
--   - Does NOT enable marketplace writes.
-- ============================================================================

BEGIN;

DO $v4_1_2_storage_repair$
DECLARE
  v_storage_objects_exists BOOLEAN := FALSE;
  v_rls_enabled            BOOLEAN := FALSE;
  v_storage_owner          TEXT;
  v_helper_oid             OID;
  v_helper_valid           BOOLEAN := FALSE;
  v_sqlstate               TEXT;
  v_err_msg                TEXT;
BEGIN
  -- 1. Verify schema "storage" exists
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_namespace
    WHERE nspname = 'storage'
  ) THEN
    RAISE WARNING 'SKIPPED_STORAGE_FREEZE_POLICY: schema "storage" does not exist; SARVEX Storage RESTRICTIVE policies were not installed.';
    RETURN;
  END IF;

  -- 2. Verify table storage.objects exists and inspect relrowsecurity (read-only)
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
    RAISE WARNING 'SKIPPED_STORAGE_FREEZE_POLICY: table storage.objects does not exist; SARVEX Storage RESTRICTIVE policies were not installed.';
    RETURN;
  END IF;

  -- 3. Verify V4.1.1 helper function exists with expected signature & properties
  v_helper_oid := pg_catalog.to_regprocedure('public.can_write_marketplace_storage_object(text)');
  IF v_helper_oid IS NULL THEN
    RAISE WARNING 'MISSING_STORAGE_HELPER: public.can_write_marketplace_storage_object(TEXT) does not exist; install V4.1.1 helper first. SARVEX Storage RESTRICTIVE policies were not installed.';
    RETURN;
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
    RAISE WARNING 'MISSING_STORAGE_HELPER: public.can_write_marketplace_storage_object(TEXT) has an unexpected signature or security attribute; expected SECURITY DEFINER RETURNS BOOLEAN. SARVEX Storage RESTRICTIVE policies were not installed.';
    RETURN;
  END IF;

  -- 4. Inspect RLS enablement without attempting ALTER TABLE as a non-owner
  IF NOT COALESCE(v_rls_enabled, FALSE) THEN
    RAISE WARNING 'CRITICAL_STORAGE_RLS_DISABLED: Row-Level Security (pg_class.relrowsecurity = FALSE) is DISABLED on storage.objects (owner="%"). Policy enforcement is NOT active until an authorized owner enables RLS on storage.objects; do NOT claim Storage protection is active.',
      COALESCE(v_storage_owner, 'unknown');
  END IF;

  -- 5. Atomically install all three AS RESTRICTIVE Storage guard policies
  --    Preserves V4.1.1 helper expression and all existing V4 PERMISSIVE policies.
  --    Any insufficient_privilege (42501) error rolls back the entire sub-block.
  --    Syntax errors, missing objects/functions, or invalid definitions propagate.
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

    IF COALESCE(v_rls_enabled, FALSE) THEN
      RAISE NOTICE 'INSTALLED_STORAGE_FREEZE_POLICY: Installed all 3 AS RESTRICTIVE policies on storage.objects (owner="%", current_user="%", relrowsecurity=TRUE).',
        COALESCE(v_storage_owner, 'unknown'), current_user;
    ELSE
      RAISE WARNING 'CRITICAL_STORAGE_RLS_DISABLED: Created all 3 AS RESTRICTIVE policies on storage.objects, but enforcement remains INACTIVE because relrowsecurity is FALSE.';
    END IF;
  EXCEPTION
    WHEN insufficient_privilege THEN
      GET STACKED DIAGNOSTICS
        v_sqlstate = RETURNED_SQLSTATE,
        v_err_msg  = MESSAGE_TEXT;
      RAISE WARNING 'SKIPPED_STORAGE_FREEZE_POLICY: Insufficient privilege (SQLSTATE %) while attempting atomic installation of SARVEX Storage RESTRICTIVE policies on storage.objects (owner="%", current_user="%", detail="%"). Entire policy sub-block rolled back cleanly; no partial policies installed.',
        v_sqlstate, COALESCE(v_storage_owner, 'unknown'), current_user, v_err_msg;
  END;
END $v4_1_2_storage_repair$;

COMMIT;
