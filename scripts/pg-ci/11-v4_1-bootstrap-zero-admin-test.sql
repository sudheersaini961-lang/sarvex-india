-- ============================================================================
-- SARVEX V4.1 CI ZERO-ADMIN INITIAL BOOTSTRAP & SECURITY BOUNDARY TEST (F-05)
-- Runs cleanly on an isolated PostgreSQL 15 / 16 / 17 database starting with
-- ZERO rows in public.sarvex_admin_allowlist and marketplace_writes_enabled=FALSE.
--
-- Strictly verifies:
--   1. Preconditions: allowlist is empty (0 rows) & marketplace_writes_enabled=FALSE
--   2. Authorization boundary: bootstrap_first_admin_for_user(uuid) &
--      bootstrap_first_admin(text) grant EXECUTE only to service_role (never
--      PUBLIC, anon, authenticated), and reject authenticated & anon callers (42501)
--   3. service_role can execute bootstrap_first_admin_for_user(uuid) while
--      marketplace writes are frozen, but service_role STILL fails is_sarvex_admin()
--   4. Unverified (email_confirmed_at IS NULL) accounts cannot claim first admin
--   5. Verified first user claims seat cleanly; re-invoking for same user is
--      idempotent (already_admin = true); invoking for a second user fails (42501)
--   6. Verified first admin receives is_sarvex_admin() = TRUE while other users,
--      anon, and service_role receive FALSE
--   7. Direct authenticated writes to sarvex_admin_allowlist or customer_profiles
--      account_role escalation fail closed (42501)
--   8. Scoped atomic rollback leaves zero synthetic users or allowlist rows
-- ============================================================================

BEGIN;

DO $v4_1_zero_admin_test$
DECLARE
  v_first_admin_uid   UUID := 'c4100000-0000-4000-8000-000000000001';
  v_second_user_uid   UUID := 'c4100000-0000-4000-8000-000000000002';
  v_unverified_uid    UUID := 'c4100000-0000-4000-8000-000000000003';

  v_existing_admins   INTEGER;
  v_writes_enabled    BOOLEAN;
  v_res               JSONB;
  v_blocked           BOOLEAN;
  v_sqlstate          TEXT;
  v_is_admin          BOOLEAN;
  v_profile_role      TEXT;
BEGIN
  -- Clear any lingering session JWT GUCs
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- 1. Preconditions: zero existing admins and fail-closed write freeze active
  SELECT count(*) INTO v_existing_admins FROM public.sarvex_admin_allowlist;
  IF v_existing_admins <> 0 THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST PRECONDITION FAIL: Expected 0 allowlist entries, found %', v_existing_admins;
  END IF;

  SELECT marketplace_writes_enabled
  INTO v_writes_enabled
  FROM sarvex_internal.marketplace_runtime_controls
  WHERE id = 1;
  IF v_writes_enabled IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST PRECONDITION FAIL: marketplace_writes_enabled expected FALSE, got %', v_writes_enabled;
  END IF;

  -- 2. Verify function execute ACLs are strictly restricted to service_role
  IF has_function_privilege('public', 'public.bootstrap_first_admin_for_user(uuid)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.bootstrap_first_admin_for_user(uuid)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.bootstrap_first_admin_for_user(uuid)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.bootstrap_first_admin_for_user(uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'ZERO_ADMIN ACL FAIL: Unexpected execute privilege on bootstrap_first_admin_for_user(uuid)';
  END IF;

  IF has_function_privilege('public', 'public.bootstrap_first_admin(text)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.bootstrap_first_admin(text)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.bootstrap_first_admin(text)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.bootstrap_first_admin(text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'ZERO_ADMIN ACL FAIL: Unexpected execute privilege on bootstrap_first_admin(text)';
  END IF;

  -- Seed synthetic test identities only via scoped v4_1_migration_backfill context
  INSERT INTO sarvex_internal.maintenance_context (txid, backend_pid, operation, target_table, target_id)
  VALUES (txid_current(), pg_backend_pid(), 'v4_1_migration_backfill', 'customer_profiles', NULL);

  INSERT INTO auth.users (id, email, email_confirmed_at, raw_user_meta_data)
  VALUES
    (v_first_admin_uid, 'za-first-admin@example.test', NOW(),  '{"full_name":"ZeroAdmin First"}'::jsonb),
    (v_second_user_uid, 'za-second-user@example.test', NOW(),  '{"full_name":"ZeroAdmin Second"}'::jsonb),
    (v_unverified_uid,  'za-unverified@example.test',  NULL,   '{"full_name":"ZeroAdmin Unverified"}'::jsonb);

  DELETE FROM sarvex_internal.maintenance_context
  WHERE txid = txid_current()
    AND backend_pid = pg_backend_pid()
    AND operation = 'v4_1_migration_backfill'
    AND target_table = 'customer_profiles';

  -- 3a. Authenticated callers cannot invoke bootstrap_first_admin_for_user(uuid)
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    SET LOCAL ROLE authenticated;
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config('request.jwt.claim.sub', v_first_admin_uid::text, true);
    PERFORM public.bootstrap_first_admin_for_user(v_first_admin_uid);
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: authenticated invoked bootstrap_first_admin_for_user (state=%)', v_sqlstate;
  END IF;

  -- 3b. anon callers cannot invoke bootstrap_first_admin_for_user(uuid)
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    SET LOCAL ROLE anon;
    PERFORM set_config('request.jwt.claim.role', 'anon', true);
    PERFORM public.bootstrap_first_admin_for_user(v_first_admin_uid);
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: anon invoked bootstrap_first_admin_for_user (state=%)', v_sqlstate;
  END IF;

  -- 3c. Authenticated & anon callers cannot invoke bootstrap_first_admin(text)
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    SET LOCAL ROLE authenticated;
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config('request.jwt.claim.sub', v_first_admin_uid::text, true);
    PERFORM public.bootstrap_first_admin('za-first-admin@example.test');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: authenticated invoked bootstrap_first_admin(text) (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    SET LOCAL ROLE anon;
    PERFORM set_config('request.jwt.claim.role', 'anon', true);
    PERFORM public.bootstrap_first_admin('za-first-admin@example.test');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: anon invoked bootstrap_first_admin(text) (state=%)', v_sqlstate;
  END IF;

  -- 4. service_role must fail unconfirmed user BEFORE granting any seat
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    SET LOCAL ROLE service_role;
    PERFORM set_config('request.jwt.claim.role', 'service_role', true);
    PERFORM public.bootstrap_first_admin_for_user(v_unverified_uid);
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: Unconfirmed user accepted for bootstrap (state=%)', v_sqlstate;
  END IF;

  -- Verify allowlist is still empty
  IF (SELECT count(*) FROM public.sarvex_admin_allowlist) <> 0 THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: Allowlist mutated on rejected unconfirmed bootstrap';
  END IF;

  -- 5. Valid service_role bootstrap succeeds under writes-freeze (TRUE)
  SET LOCAL ROLE service_role;
  PERFORM set_config('request.jwt.claim.role', 'service_role', true);

  -- Assert service_role is NOT granted application admin privilege before OR after bootstrap
  SELECT public.is_sarvex_admin() INTO v_is_admin;
  IF v_is_admin IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: service_role unexpectedly passed is_sarvex_admin() before bootstrap';
  END IF;

  v_res := public.bootstrap_first_admin_for_user(v_first_admin_uid);
  IF COALESCE((v_res ->> 'success')::boolean, FALSE) IS DISTINCT FROM TRUE
     OR COALESCE((v_res ->> 'already_admin')::boolean, TRUE) IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: Initial bootstrap failed under service_role: %', v_res;
  END IF;

  SELECT public.is_sarvex_admin() INTO v_is_admin;
  IF v_is_admin IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: service_role gained is_sarvex_admin() = TRUE after bootstrap';
  END IF;

  -- Idempotent re-invocation for the exact same admin returns already_admin = true
  v_res := public.bootstrap_first_admin_for_user(v_first_admin_uid);
  IF COALESCE((v_res ->> 'success')::boolean, FALSE) IS DISTINCT FROM TRUE
     OR COALESCE((v_res ->> 'already_admin')::boolean, FALSE) IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: Idempotent re-bootstrap did not report already_admin=true: %', v_res;
  END IF;

  -- Second distinct verified user MUST be rejected permanently once admin exists
  v_res := public.bootstrap_first_admin_for_user(v_second_user_uid);
  IF COALESCE((v_res ->> 'success')::boolean, TRUE) IS DISTINCT FROM FALSE
     OR (v_res ->> 'code') IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: Second user unexpectedly allowed to bootstrap admin seat: %', v_res;
  END IF;

  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);

  -- 6. Verify exactly 1 allowlist row & profile synced for first admin only
  IF (SELECT count(*) FROM public.sarvex_admin_allowlist) <> 1 THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: Expected exactly 1 allowlist row after bootstrap';
  END IF;

  SELECT account_role INTO v_profile_role
  FROM public.customer_profiles
  WHERE owner_id = v_first_admin_uid;
  IF v_profile_role IS DISTINCT FROM 'admin' THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: First admin profile account_role expected admin, got %', v_profile_role;
  END IF;

  -- 7. Verify authenticated role check: first admin = TRUE, second user = FALSE, anon = FALSE
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_first_admin_uid::text, true);
  IF public.is_sarvex_admin() IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: Verified first admin failed is_sarvex_admin()';
  END IF;

  PERFORM set_config('request.jwt.claim.sub', v_second_user_uid::text, true);
  IF public.is_sarvex_admin() IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: Non-admin authenticated user passed is_sarvex_admin()';
  END IF;

  -- Direct customer_profiles or allowlist tampering by authenticated user must fail (42501)
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    UPDATE public.customer_profiles SET account_role = 'admin' WHERE owner_id = v_second_user_uid;
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: Authenticated user escalated account_role (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    INSERT INTO public.sarvex_admin_allowlist (id, user_id, email)
    VALUES (gen_random_uuid(), v_second_user_uid, 'za-second-user@example.test');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: Authenticated user wrote sarvex_admin_allowlist directly (state=%)', v_sqlstate;
  END IF;

  RESET ROLE;
  SET LOCAL ROLE anon;
  PERFORM set_config('request.jwt.claim.role', 'anon', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  IF public.is_sarvex_admin() IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: anon passed is_sarvex_admin()';
  END IF;

  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);

  -- 8. Write freeze must remain FALSE throughout zero-admin bootstrap flow
  SELECT marketplace_writes_enabled
  INTO v_writes_enabled
  FROM sarvex_internal.marketplace_runtime_controls
  WHERE id = 1;
  IF v_writes_enabled IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'ZERO_ADMIN TEST FAIL: marketplace_writes_enabled mutated during zero-admin test';
  END IF;

  RAISE NOTICE 'ZERO_ADMIN BOOTSTRAP & SECURITY BOUNDARY TEST PASSED CLEANLY.';
END $v4_1_zero_admin_test$;

-- Always roll back synthetic users, allowlist rows, and customer_profiles cleanly
ROLLBACK;
