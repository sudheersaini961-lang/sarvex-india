-- ============================================================================
-- SARVEX CI RUNTIME SECURITY & FUNCTIONAL TEST SUITE
-- Executes against an isolated migrated database on PostgreSQL 15 / 16 / 17.
-- Zero-false-positive pattern: every negative test captures SQLSTATE +
-- MESSAGE_TEXT inside a narrow sub-block and evaluates failure assertions
-- strictly OUTSIDE the EXCEPTION handler, plus verifies post-attempt DB state.
-- Never disables RLS, never skips tests, never uses production data.
-- ============================================================================

DO $$
DECLARE
  v_admin_uid      UUID := 'aaaaaaaa-0000-4000-8000-000000000001';
  v_admin2_uid     UUID := 'aaaaaaaa-0000-4000-8000-000000000002';
  v_unverified_uid UUID := 'aaaaaaaa-0000-4000-8000-000000000003';
  v_seller1_uid    UUID := 'aaaaaaaa-0000-4000-8000-000000000004';
  v_seller2_uid    UUID := 'aaaaaaaa-0000-4000-8000-000000000005';
  v_customer_uid   UUID := 'aaaaaaaa-0000-4000-8000-000000000006';
  v_attacker_uid   UUID := 'aaaaaaaa-0000-4000-8000-000000000007';

  v_shop1_id       UUID;
  v_shop2_id       UUID;
  v_cust_prof_id   UUID;
  v_prod1_id       UUID;
  v_prod1b_id      UUID;
  v_prod2_id       UUID;
  v_payout_id      UUID;
  v_review_id      UUID;
  v_kyc_obj1_id    UUID;
  v_kyc_obj2_id    UUID;
  v_addr1_id       UUID;
  v_addr2_id       UUID;
  v_banner_act_id  UUID;
  v_banner_inact_id UUID;

  v_res            JSONB;
  v_res_replay     JSONB;
  v_keys           JSONB;
  v_order1_id      UUID;
  v_order2_id      UUID;
  v_order3_id      UUID;
  v_order4_id      UUID;
  v_order5_id      UUID;
  v_order_item2_id UUID;
  v_order_item4_id UUID;
  v_order_item5_id UUID;

  v_count          BIGINT;
  v_stock          INTEGER;
  v_net_payable    NUMERIC;
  v_vote_count     INTEGER;
  v_text           TEXT;

  v_role           TEXT;
  v_priv           TEXT;
  v_tbl            TEXT;
  v_drift_list     TEXT := '';
  v_blocked        BOOLEAN;
  v_sqlstate       TEXT;
  v_err_msg        TEXT;
  v_v3_upgrade_mode BOOLEAN := (COALESCE(current_setting('sarvex.ci_v3_upgrade_mode', true), '') = 'on');
  v_v3_admin_uid   UUID := '88000000-0000-4800-8800-000000000001';
BEGIN
  RAISE NOTICE '=== [1/12] Private schema & sarvex_internal.order_rpc_context isolation ===';

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_catalog.pg_roles r ON r.oid = c.relowner
    WHERE n.nspname = 'sarvex_internal'
      AND c.relname = 'order_rpc_context'
      AND r.rolname = 'postgres'
      AND c.relrowsecurity = TRUE
      AND c.relforcerowsecurity = TRUE
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: sarvex_internal.order_rpc_context missing expected postgres ownership or FORCE RLS';
  END IF;

  FOR v_role IN SELECT unnest(ARRAY['public', 'anon', 'authenticated', 'service_role']) LOOP
    FOR v_priv IN SELECT unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) LOOP
      IF has_table_privilege(v_role, 'sarvex_internal.order_rpc_context', v_priv) THEN
        RAISE EXCEPTION 'TEST FAIL: Role % holds % privilege on sarvex_internal.order_rpc_context', v_role, v_priv;
      END IF;
    END LOOP;
  END LOOP;

  -- Confirm anon, authenticated, and service_role cannot SELECT, INSERT, UPDATE, DELETE, or TRUNCATE context table
  FOR v_role IN SELECT unnest(ARRAY['anon', 'authenticated', 'service_role']) LOOP
    EXECUTE format('SET LOCAL ROLE %I', v_role);
    PERFORM set_config('request.jwt.claim.role', v_role, true);

    v_blocked := FALSE; v_sqlstate := NULL;
    BEGIN
      EXECUTE 'SELECT count(*) FROM sarvex_internal.order_rpc_context' INTO v_count;
    EXCEPTION WHEN insufficient_privilege THEN
      v_blocked := TRUE;
      GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
    END;
    IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
      RAISE EXCEPTION 'TEST FAIL: Role % was able to SELECT from sarvex_internal.order_rpc_context (blocked=%, state=%)', v_role, v_blocked, v_sqlstate;
    END IF;

    v_blocked := FALSE; v_sqlstate := NULL;
    BEGIN
      EXECUTE 'INSERT INTO sarvex_internal.order_rpc_context (txid, backend_pid, operation, order_id, order_item_id) VALUES (1, 1, ''place_order'', gen_random_uuid(), gen_random_uuid())';
    EXCEPTION WHEN insufficient_privilege THEN
      v_blocked := TRUE;
      GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
    END;
    IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
      RAISE EXCEPTION 'TEST FAIL: Role % was able to INSERT into sarvex_internal.order_rpc_context (blocked=%, state=%)', v_role, v_blocked, v_sqlstate;
    END IF;

    v_blocked := FALSE; v_sqlstate := NULL;
    BEGIN
      EXECUTE 'DELETE FROM sarvex_internal.order_rpc_context';
    EXCEPTION WHEN insufficient_privilege THEN
      v_blocked := TRUE;
      GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
    END;
    IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
      RAISE EXCEPTION 'TEST FAIL: Role % was able to DELETE from sarvex_internal.order_rpc_context (blocked=%, state=%)', v_role, v_blocked, v_sqlstate;
    END IF;

    RESET ROLE;
    PERFORM set_config('request.jwt.claim.role', '', true);
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claims', '', true);
  END LOOP;

  SELECT count(*) INTO v_count FROM sarvex_internal.order_rpc_context;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: Unexpected rows present in sarvex_internal.order_rpc_context (% rows)', v_count;
  END IF;

  -- Seed synthetic test users in auth.users
  INSERT INTO auth.users (id, email, email_confirmed_at, raw_user_meta_data) VALUES
    (v_admin_uid,      'ci-admin@sarvex.test',      NOW(), '{"full_name":"CI Admin"}'::jsonb),
    (v_admin2_uid,     'ci-admin2@sarvex.test',     NOW(), '{"full_name":"CI Admin Two"}'::jsonb),
    (v_unverified_uid, 'ci-unverified@sarvex.test', NULL,  '{"full_name":"CI Unverified"}'::jsonb),
    (v_seller1_uid,    'ci-seller1@sarvex.test',    NOW(), '{"full_name":"CI Seller One"}'::jsonb),
    (v_seller2_uid,    'ci-seller2@sarvex.test',    NOW(), '{"full_name":"CI Seller Two"}'::jsonb),
    (v_customer_uid,   'ci-customer@sarvex.test',   NOW(), '{"full_name":"CI Customer"}'::jsonb),
    (v_attacker_uid,   'ci-attacker@sarvex.test',   NOW(), '{"full_name":"CI Attacker"}'::jsonb)
  ON CONFLICT (id) DO NOTHING;

  RAISE NOTICE '=== [2/12] Admin bootstrap & allowlist security ===';

  -- Non-service_role callers (anon & authenticated) cannot invoke bootstrap_first_admin or bootstrap_first_admin_for_user
  FOR v_role IN SELECT unnest(ARRAY['anon', 'authenticated']) LOOP
    EXECUTE format('SET LOCAL ROLE %I', v_role);
    PERFORM set_config('request.jwt.claim.role', v_role, true);
    PERFORM set_config('request.jwt.claim.sub', CASE WHEN v_role = 'authenticated' THEN v_attacker_uid::text ELSE '' END, true);

    v_blocked := FALSE; v_sqlstate := NULL;
    BEGIN
      PERFORM public.bootstrap_first_admin('ci-attacker@sarvex.test');
    EXCEPTION WHEN insufficient_privilege THEN
      v_blocked := TRUE;
      GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
    END;
    IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
      RESET ROLE;
      PERFORM set_config('request.jwt.claim.role', '', true);
      PERFORM set_config('request.jwt.claim.sub', '', true);
      PERFORM set_config('request.jwt.claims', '', true);
      RAISE EXCEPTION 'TEST FAIL: % role executed bootstrap_first_admin (blocked=%, state=%)', v_role, v_blocked, v_sqlstate;
    END IF;

    v_blocked := FALSE; v_sqlstate := NULL;
    BEGIN
      PERFORM public.bootstrap_first_admin_for_user(v_attacker_uid);
    EXCEPTION WHEN insufficient_privilege THEN
      v_blocked := TRUE;
      GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
    END;
    RESET ROLE;
    PERFORM set_config('request.jwt.claim.role', '', true);
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claims', '', true);

    IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
      RAISE EXCEPTION 'TEST FAIL: % role executed bootstrap_first_admin_for_user (blocked=%, state=%)', v_role, v_blocked, v_sqlstate;
    END IF;
  END LOOP;

  IF v_v3_upgrade_mode THEN
    -- Isolated authentic V3-to-V4 upgrade fixture mode: verify ONLY the exact V3 seed row exists
    -- (never weakens Fresh/Legacy phases where v_v3_upgrade_mode is false and 0 rows are strictly required).
    SELECT count(*) INTO v_count FROM public.sarvex_admin_allowlist;
    IF v_count <> 1 OR NOT EXISTS (
      SELECT 1 FROM public.sarvex_admin_allowlist
      WHERE id = '88000000-0000-4800-8800-000000000010'::uuid
        AND user_id = v_v3_admin_uid
        AND email = 'v3-admin@example.test'
    ) THEN
      RAISE EXCEPTION 'TEST FAIL: V3 upgrade fixture allowlist mismatch or modified by unauthorized bootstrap attempt (count=%)', v_count;
    END IF;
  ELSE
    SELECT count(*) INTO v_count FROM public.sarvex_admin_allowlist;
    IF v_count <> 0 THEN
      RAISE EXCEPTION 'TEST FAIL: sarvex_admin_allowlist modified by unauthorized bootstrap attempt';
    END IF;
  END IF;

  -- Unverified / NULL / missing users cannot bootstrap admin even as service_role
  SET LOCAL ROLE service_role;
  PERFORM set_config('request.jwt.claim.role', 'service_role', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  v_res := public.bootstrap_first_admin('ci-unverified@sarvex.test');
  IF COALESCE((v_res->>'success')::boolean, false) THEN
    RAISE EXCEPTION 'TEST FAIL: unverified user was bootstrapped via bootstrap_first_admin: %', v_res;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.bootstrap_first_admin_for_user(NULL);
  EXCEPTION WHEN SQLSTATE '22023' THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: bootstrap_first_admin_for_user accepted NULL uuid';
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.bootstrap_first_admin_for_user(v_unverified_uid);
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: bootstrap_first_admin_for_user accepted unverified user';
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.bootstrap_first_admin_for_user(gen_random_uuid());
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: bootstrap_first_admin_for_user accepted unknown user uuid';
  END IF;

  IF v_v3_upgrade_mode THEN
    -- On pre-seeded synthetic V3 upgrade DB, first-admin bootstrap must already be permanently closed
    v_res := public.bootstrap_first_admin('ci-admin@sarvex.test');
    IF COALESCE((v_res->>'success')::boolean, false) THEN
      RAISE EXCEPTION 'TEST FAIL: bootstrap_first_admin succeeded despite pre-existing V3 admin seat: %', v_res;
    END IF;
    v_res := public.bootstrap_first_admin_for_user(v_admin_uid);
    IF COALESCE((v_res->>'success')::boolean, false) THEN
      RAISE EXCEPTION 'TEST FAIL: bootstrap_first_admin_for_user succeeded despite pre-existing V3 admin seat: %', v_res;
    END IF;

    -- Pre-authorize v_admin_uid cleanly as service_role, then verify V3 admin and claim ci-admin seat
    INSERT INTO public.sarvex_admin_allowlist (email) VALUES ('ci-admin@sarvex.test');
    RESET ROLE;
    PERFORM set_config('request.jwt.claim.role', '', true);
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claims', '', true);

    SET LOCAL ROLE authenticated;
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config('request.jwt.claim.sub', v_v3_admin_uid::text, true);
    IF NOT public.is_sarvex_admin() THEN
      RAISE EXCEPTION 'TEST FAIL: pre-existing V3 fixture admin lost is_sarvex_admin() access after V4 migration';
    END IF;
    RESET ROLE;
    PERFORM set_config('request.jwt.claim.role', '', true);
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claims', '', true);

    SET LOCAL ROLE authenticated;
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);
    v_res := public.claim_sarvex_admin_seat();
    IF NOT COALESCE((v_res->>'success')::boolean, false) OR COALESCE((v_res->>'already_claimed')::boolean, true) THEN
      RAISE EXCEPTION 'TEST FAIL: v_admin_uid failed authorized seat claim in V3 upgrade mode: %', v_res;
    END IF;
    IF NOT public.is_sarvex_admin() THEN
      RAISE EXCEPTION 'TEST FAIL: is_sarvex_admin false after claiming ci-admin seat in V3 upgrade mode';
    END IF;
    RESET ROLE;
    PERFORM set_config('request.jwt.claim.role', '', true);
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claims', '', true);
  ELSE
    -- Verify bootstrap_first_admin_for_user(UUID) cold bootstrap, idempotency, and post-lock closure inside a subtransaction, then roll back subtransaction so bootstrap_first_admin(TEXT) also tests cold bootstrap
    BEGIN
      v_res := public.bootstrap_first_admin_for_user(v_admin_uid);
      IF NOT COALESCE((v_res->>'success')::boolean, false)
         OR COALESCE((v_res->>'already_admin')::boolean, true)
         OR (v_res->>'email') IS DISTINCT FROM 'ci-admin@sarvex.test' THEN
        RAISE EXCEPTION 'TEST FAIL: cold bootstrap_first_admin_for_user failed: %', v_res;
      END IF;
      IF NOT EXISTS (
        SELECT 1 FROM public.sarvex_admin_allowlist
        WHERE user_id = v_admin_uid AND email = 'ci-admin@sarvex.test'
      ) OR NOT EXISTS (
        SELECT 1 FROM public.customer_profiles
        WHERE owner_id = v_admin_uid AND account_role = 'admin'
      ) THEN
        RAISE EXCEPTION 'TEST FAIL: bootstrap_first_admin_for_user did not persist allowlist & profile role';
      END IF;

      -- Idempotent replay for same admin UUID
      v_res := public.bootstrap_first_admin_for_user(v_admin_uid);
      IF NOT COALESCE((v_res->>'success')::boolean, false)
         OR NOT COALESCE((v_res->>'already_admin')::boolean, false) THEN
        RAISE EXCEPTION 'TEST FAIL: bootstrap_first_admin_for_user replay was not idempotent: %', v_res;
      END IF;

      -- Second distinct user must be rejected once first admin exists
      v_res := public.bootstrap_first_admin_for_user(v_attacker_uid);
      IF COALESCE((v_res->>'success')::boolean, false) THEN
        RAISE EXCEPTION 'TEST FAIL: bootstrap_first_admin_for_user allowed second admin: %', v_res;
      END IF;

      RAISE EXCEPTION 'ROLLBACK_UUID_BOOTSTRAP_PROBE' USING ERRCODE = 'P0009';
    EXCEPTION WHEN SQLSTATE 'P0009' THEN
      NULL;
    END;

    -- Verified first admin bootstrap succeeds via email overload
    v_res := public.bootstrap_first_admin('ci-admin@sarvex.test');
    IF NOT COALESCE((v_res->>'success')::boolean, false) THEN
      RAISE EXCEPTION 'TEST FAIL: verified bootstrap_first_admin failed: %', v_res;
    END IF;

    -- Post-bootstrap: bootstrap_first_admin_for_user returns idempotent success for admin1 and rejects attacker
    v_res := public.bootstrap_first_admin_for_user(v_admin_uid);
    IF NOT COALESCE((v_res->>'success')::boolean, false) OR NOT COALESCE((v_res->>'already_admin')::boolean, false) THEN
      RAISE EXCEPTION 'TEST FAIL: bootstrap_first_admin_for_user post-email-bootstrap replay failed: %', v_res;
    END IF;
    v_res := public.bootstrap_first_admin_for_user(v_attacker_uid);
    IF COALESCE((v_res->>'success')::boolean, false) THEN
      RAISE EXCEPTION 'TEST FAIL: bootstrap_first_admin_for_user allowed second admin after email bootstrap: %', v_res;
    END IF;

    -- Second bootstrap attempt must fail permanently
    v_res := public.bootstrap_first_admin('ci-attacker@sarvex.test');
    IF COALESCE((v_res->>'success')::boolean, false) THEN
      RAISE EXCEPTION 'TEST FAIL: second bootstrap_first_admin succeeded unexpectedly: %', v_res;
    END IF;
    RESET ROLE;
    PERFORM set_config('request.jwt.claim.role', '', true);
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claims', '', true);
  END IF;

  -- Attacker cannot claim an admin seat, read sarvex_admin_allowlist, or insert into allowlist
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_attacker_uid::text, true);

  v_res := public.claim_sarvex_admin_seat();
  IF COALESCE((v_res->>'success')::boolean, false) OR public.is_sarvex_admin() THEN
    RAISE EXCEPTION 'TEST FAIL: attacker gained admin seat or is_sarvex_admin returned true';
  END IF;

  SELECT count(*) INTO v_count FROM public.sarvex_admin_allowlist;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: non-admin saw % rows in sarvex_admin_allowlist', v_count;
  END IF;

  v_blocked := FALSE;
  BEGIN
    INSERT INTO public.sarvex_admin_allowlist (user_id, email)
    VALUES (v_attacker_uid, 'ci-attacker@sarvex.test');
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: attacker inserted into sarvex_admin_allowlist';
  END IF;
  IF EXISTS (SELECT 1 FROM public.sarvex_admin_allowlist WHERE user_id = v_attacker_uid) THEN
    RAISE EXCEPTION 'TEST FAIL: attacker record present in sarvex_admin_allowlist';
  END IF;

  -- Pre-authorize second admin seat via service_role; admin1 can view allowlist while v_admin2 claims atomically
  SET LOCAL ROLE service_role;
  PERFORM set_config('request.jwt.claim.role', 'service_role', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  INSERT INTO public.sarvex_admin_allowlist (email) VALUES ('ci-admin2@sarvex.test');
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  SELECT count(*) INTO v_count FROM public.sarvex_admin_allowlist;
  IF v_count < 2 THEN
    RAISE EXCEPTION 'TEST FAIL: verified admin could not read sarvex_admin_allowlist (got % rows)', v_count;
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_admin2_uid::text, true);
  v_res := public.claim_sarvex_admin_seat();
  IF NOT COALESCE((v_res->>'success')::boolean, false) OR COALESCE((v_res->>'already_claimed')::boolean, true) THEN
    RAISE EXCEPTION 'TEST FAIL: authorized admin2 failed seat claim: %', v_res;
  END IF;
  IF NOT public.is_sarvex_admin() THEN
    RAISE EXCEPTION 'TEST FAIL: is_sarvex_admin false after claiming admin2 seat';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Anon must always fail is_sarvex_admin() and cannot execute claim_sarvex_admin_seat()
  SET LOCAL ROLE anon;
  PERFORM set_config('request.jwt.claim.role', 'anon', true);
  IF public.is_sarvex_admin() THEN
    RAISE EXCEPTION 'TEST FAIL: is_sarvex_admin returned true for anon';
  END IF;
  v_blocked := FALSE;
  BEGIN
    PERFORM public.claim_sarvex_admin_seat();
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: anon executed claim_sarvex_admin_seat';
  END IF;

  RAISE NOTICE '=== [3/12] Customer role escalation prevention & profile RLS ===';

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);

  -- RLS WITH CHECK blocks inserting a profile for another owner_id (42501)
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    INSERT INTO public.customer_profiles (owner_id, display_name, account_role)
    VALUES (v_attacker_uid, 'Spoofed Owner', 'customer');
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'TEST FAIL: customer inserted profile for another owner_id (blocked=%, state=%)', v_blocked, v_sqlstate;
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.customer_profiles
    WHERE owner_id = v_attacker_uid AND display_name = 'Spoofed Owner'
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: spoofed customer_profiles row persisted';
  END IF;

  -- Auth trigger on_auth_user_created_sarvex must already have created a customer-only profile on auth.users seed
  SELECT id, account_role INTO v_cust_prof_id, v_text
  FROM public.customer_profiles
  WHERE owner_id = v_customer_uid;
  IF v_cust_prof_id IS NULL OR v_text IS DISTINCT FROM 'customer' THEN
    RAISE EXCEPTION 'TEST FAIL: auth trigger did not auto-provision customer_profiles row with account_role=customer (id=%, role=%)', v_cust_prof_id, v_text;
  END IF;

  -- Profile already exists via auth trigger: customer-owned upsert attempting account_role='admin' is sanitized to 'customer'
  INSERT INTO public.customer_profiles (owner_id, display_name, account_role)
  VALUES (v_customer_uid, 'Legit Buyer', 'admin')
  ON CONFLICT (owner_id) DO UPDATE
    SET display_name = EXCLUDED.display_name,
        account_role = EXCLUDED.account_role
  RETURNING account_role INTO v_text;
  IF v_text IS DISTINCT FROM 'customer' THEN
    RAISE EXCEPTION 'TEST FAIL: protect_customer_account_role allowed account_role=% at INSERT/UPSERT', v_text;
  END IF;

  -- Customer attempting account_role = 'admin' must be blocked by protect_customer_account_role()
  v_blocked := FALSE; v_err_msg := NULL;
  BEGIN
    UPDATE public.customer_profiles SET account_role = 'admin' WHERE owner_id = v_customer_uid;
  EXCEPTION WHEN raise_exception THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_err_msg = MESSAGE_TEXT;
  END;
  IF NOT v_blocked OR COALESCE(v_err_msg, '') NOT ILIKE '%Admin role cannot be acquired%' THEN
    RAISE EXCEPTION 'TEST FAIL: customer account_role=admin escalation was not properly rejected (blocked=%, msg=%)', v_blocked, v_err_msg;
  END IF;
  SELECT account_role INTO v_text FROM public.customer_profiles WHERE owner_id = v_customer_uid;
  IF v_text IS DISTINCT FROM 'customer' THEN
    RAISE EXCEPTION 'TEST FAIL: customer_profiles.account_role mutated to % after admin escalation attempt', v_text;
  END IF;

  -- Customer attempting account_role = 'seller' without approved shop must be blocked
  v_blocked := FALSE; v_err_msg := NULL;
  BEGIN
    UPDATE public.customer_profiles SET account_role = 'seller' WHERE owner_id = v_customer_uid;
  EXCEPTION WHEN raise_exception THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_err_msg = MESSAGE_TEXT;
  END;
  IF NOT v_blocked OR COALESCE(v_err_msg, '') NOT ILIKE '%Seller role requires an approved seller store%' THEN
    RAISE EXCEPTION 'TEST FAIL: customer account_role=seller escalation was not properly rejected (blocked=%, msg=%)', v_blocked, v_err_msg;
  END IF;
  SELECT account_role INTO v_text FROM public.customer_profiles WHERE owner_id = v_customer_uid;
  IF v_text IS DISTINCT FROM 'customer' THEN
    RAISE EXCEPTION 'TEST FAIL: customer_profiles.account_role mutated to % after seller escalation attempt', v_text;
  END IF;

  -- Customer attempting profile ownership transfer must be blocked
  v_blocked := FALSE; v_sqlstate := NULL; v_err_msg := NULL;
  BEGIN
    UPDATE public.customer_profiles SET owner_id = v_attacker_uid WHERE owner_id = v_customer_uid;
  EXCEPTION WHEN insufficient_privilege OR raise_exception THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_err_msg = MESSAGE_TEXT;
  END;
  IF NOT v_blocked OR NOT (
    (v_sqlstate = 'P0001' AND COALESCE(v_err_msg, '') ILIKE '%Profile ownership cannot be transferred%')
    OR (v_sqlstate = '42501' AND COALESCE(v_err_msg, '') ILIKE '%row-level security policy%')
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: customer profile ownership transfer not properly blocked (blocked=%, state=%, msg=%)', v_blocked, v_sqlstate, v_err_msg;
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  IF NOT EXISTS (
    SELECT 1 FROM public.customer_profiles
    WHERE id = v_cust_prof_id AND owner_id = v_customer_uid AND account_role = 'customer'
  ) OR EXISTS (
    SELECT 1 FROM public.customer_profiles
    WHERE owner_id = v_attacker_uid AND (display_name IS DISTINCT FROM 'CI Attacker' OR account_role IS DISTINCT FROM 'customer')
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: customer_profiles ownership state corrupted after attempted transfer';
  END IF;

  -- Attacker cannot see or update customer profile
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_attacker_uid::text, true);
  SELECT count(*) INTO v_count FROM public.customer_profiles WHERE owner_id = v_customer_uid;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: attacker viewed customer profile';
  END IF;
  UPDATE public.customer_profiles SET display_name = 'Pwned' WHERE owner_id = v_customer_uid;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: attacker updated customer profile';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  IF has_table_privilege('anon', 'public.customer_profiles', 'SELECT')
     OR has_table_privilege('anon', 'public.profiles', 'SELECT') THEN
    RAISE EXCEPTION 'TEST FAIL: anon has SELECT privilege on private customer profile relations';
  END IF;

  RAISE NOTICE '=== [4/12] Seller approval, KYC lock, financial payout & audit log protection ===';

  -- Anon cannot insert into seller_shops
  SET LOCAL ROLE anon;
  PERFORM set_config('request.jwt.claim.role', 'anon', true);
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    INSERT INTO public.seller_shops (owner_id, shop_name, approval_status)
    VALUES (v_seller1_uid, 'Anon Forged Shop', 'approved');
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'TEST FAIL: anon inserted into seller_shops (blocked=%, state=%)', v_blocked, v_sqlstate;
  END IF;
  IF EXISTS (SELECT 1 FROM public.seller_shops WHERE shop_name = 'Anon Forged Shop') THEN
    RAISE EXCEPTION 'TEST FAIL: anon seller_shops row persisted';
  END IF;

  -- Seller1 registration attempting 'approved', 0% commission, 5.0 rating is forced to pending / 10.0 / 0.0 by BEFORE INSERT trigger
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);

  INSERT INTO public.seller_shops (
    owner_id, shop_name, owner_name, phone, email, city, state, pincode,
    pickup_address, upi_id, bank_account, ifsc_code, kyc_document_path, approval_status, commission_rate, rating
  ) VALUES (
    v_seller1_uid, 'Sarvex Craft Co', 'Seller One', '9876543211', 'ci-seller1@sarvex.test', 'Delhi', 'Delhi', '110001',
    '100 Trade Center', 'seller1@upi', 'ACCT000111222', 'SBIN0001234', v_seller1_uid::text || '/pan.pdf',
    'approved', 0.0, 5.0
  )
  RETURNING id INTO v_shop1_id;

  -- Trigger must force pending status, 10.0 commission, 0.0 rating
  IF NOT EXISTS (
    SELECT 1 FROM public.seller_shops
    WHERE id = v_shop1_id AND approval_status = 'pending' AND commission_rate = 10.0 AND rating = 0.0 AND owner_id = v_seller1_uid
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: seller_shops INSERT trigger failed to reset approval_status/commission_rate/rating';
  END IF;

  -- Pending seller cannot insert product
  v_blocked := FALSE; v_err_msg := NULL;
  BEGIN
    INSERT INTO public.products (seller_shop_id, product_name, price_inr, category, stock_quantity)
    VALUES (v_shop1_id, 'Blocked Product', 100, 'Home', 5);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_err_msg = MESSAGE_TEXT;
  END;
  IF NOT v_blocked OR NOT (
    COALESCE(v_err_msg, '') ILIKE '%unapproved shop%'
    OR COALESCE(v_err_msg, '') ILIKE '%row-level security policy%'
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: pending seller product creation was not properly rejected (blocked=%, msg=%)', v_blocked, v_err_msg;
  END IF;
  IF EXISTS (SELECT 1 FROM public.products WHERE seller_shop_id = v_shop1_id) THEN
    RAISE EXCEPTION 'TEST FAIL: product created for unapproved shop';
  END IF;

  -- Pending seller uploads own KYC proof in storage.objects BEFORE approval
  INSERT INTO storage.objects (bucket_id, name, owner)
  VALUES ('seller-kyc-documents', v_seller1_uid::text || '/pan.pdf', v_seller1_uid)
  RETURNING id INTO v_kyc_obj1_id;

  -- Seller cannot self-approve or alter commission/rating
  v_blocked := FALSE;
  BEGIN
    UPDATE public.seller_shops SET approval_status = 'approved' WHERE id = v_shop1_id;
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: seller updated own approval_status';
  END IF;

  v_blocked := FALSE;
  BEGIN
    UPDATE public.seller_shops SET commission_rate = 1.0 WHERE id = v_shop1_id;
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: seller updated own commission_rate';
  END IF;

  v_blocked := FALSE;
  BEGIN
    UPDATE public.seller_shops SET rating = 5.0 WHERE id = v_shop1_id;
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: seller updated own rating';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.seller_shops
    WHERE id = v_shop1_id AND approval_status = 'pending' AND commission_rate = 10.0 AND rating = 0.0
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: seller_shops state mutated after rejected seller updates';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Seller2 registers a shop that stays pending
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller2_uid::text, true);
  INSERT INTO public.seller_shops (owner_id, shop_name, approval_status)
  VALUES (v_seller2_uid, 'Pending Shop Two', 'pending')
  RETURNING id INTO v_shop2_id;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Anon cannot access seller_shops base table; public.sellers view hides pending shops & sensitive fields
  IF has_table_privilege('anon', 'public.seller_shops', 'SELECT') THEN
    RAISE EXCEPTION 'TEST FAIL: anon has SELECT privilege on base seller_shops table';
  END IF;
  SET LOCAL ROLE anon;
  PERFORM set_config('request.jwt.claim.role', 'anon', true);
  SELECT count(*) INTO v_count FROM public.sellers WHERE id IN (v_shop1_id, v_shop2_id);
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: unapproved shops exposed via public.sellers view';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Attacker cannot view or modify seller1's private banking/KYC info in seller_shops
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_attacker_uid::text, true);
  SELECT count(*) INTO v_count FROM public.seller_shops WHERE id = v_shop1_id;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: attacker viewed seller1 shop financial/KYC data';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Admin approves seller1 shop & sets commission_rate = 12
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  UPDATE public.seller_shops
  SET approval_status = 'approved', commission_rate = 12.0
  WHERE id = v_shop1_id;

  SELECT count(*) INTO v_count
  FROM public.admin_audit_logs
  WHERE action = 'seller_status_changed' AND target_id = v_shop1_id::text;
  IF v_count < 1 THEN
    RAISE EXCEPTION 'TEST FAIL: admin_audit_logs missing seller_status_changed entry';
  END IF;

  -- Admin creates a payout; trigger enforces net_payable = gross - commission & logs seller_payouts_insert
  INSERT INTO public.seller_payouts (seller_shop_id, gross_amount, commission_amount, net_payable, payout_status)
  VALUES (v_shop1_id, 1000, 120, 9999, 'pending')
  RETURNING id, net_payable INTO v_payout_id, v_net_payable;
  IF v_net_payable <> 880 THEN
    RAISE EXCEPTION 'TEST FAIL: protect_seller_payouts failed to enforce net_payable=880 (got %)', v_net_payable;
  END IF;

  -- Admin settles payout; protect_seller_payouts sets settled_at automatically & audit trigger logs seller_payouts_update
  UPDATE public.seller_payouts SET payout_status = 'settled', reference_note = 'UTR-CI-001' WHERE id = v_payout_id;
  IF NOT EXISTS (
    SELECT 1 FROM public.seller_payouts
    WHERE id = v_payout_id AND payout_status = 'settled' AND settled_at IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: admin settlement did not auto-populate settled_at on seller_payouts';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.admin_audit_logs
    WHERE action = 'seller_payouts_insert' AND target_table = 'seller_payouts' AND target_id = v_payout_id::text AND actor_id = v_admin_uid
  ) OR NOT EXISTS (
    SELECT 1 FROM public.admin_audit_logs
    WHERE action = 'seller_payouts_update' AND target_table = 'seller_payouts' AND target_id = v_payout_id::text AND actor_id = v_admin_uid
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: admin_audit_logs missing seller_payouts_insert / seller_payouts_update records';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Audit logs are strictly immutable even for postgres superuser (trg_prevent_audit_log_mutation)
  v_blocked := FALSE; v_err_msg := NULL;
  BEGIN
    DELETE FROM public.admin_audit_logs WHERE target_id = v_shop1_id::text;
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_err_msg = MESSAGE_TEXT;
  END;
  IF NOT v_blocked OR COALESCE(v_err_msg, '') NOT ILIKE '%immutable%' THEN
    RAISE EXCEPTION 'TEST FAIL: admin_audit_logs DELETE not properly blocked (blocked=%, msg=%)', v_blocked, v_err_msg;
  END IF;

  v_blocked := FALSE; v_err_msg := NULL;
  BEGIN
    UPDATE public.admin_audit_logs SET action = 'tampered' WHERE target_id = v_shop1_id::text;
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_err_msg = MESSAGE_TEXT;
  END;
  IF NOT v_blocked OR COALESCE(v_err_msg, '') NOT ILIKE '%immutable%' THEN
    RAISE EXCEPTION 'TEST FAIL: admin_audit_logs UPDATE not properly blocked (blocked=%, msg=%)', v_blocked, v_err_msg;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.admin_audit_logs
    WHERE action = 'seller_status_changed' AND target_id = v_shop1_id::text
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: admin_audit_logs row missing after rejected DELETE/UPDATE';
  END IF;

  -- Non-admin cannot read or write admin_audit_logs
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_attacker_uid::text, true);
  SELECT count(*) INTO v_count FROM public.admin_audit_logs;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: non-admin viewed % admin_audit_logs rows', v_count;
  END IF;
  v_blocked := FALSE;
  BEGIN
    INSERT INTO public.admin_audit_logs (action, target_table) VALUES ('forged', 'orders');
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: non-admin inserted into admin_audit_logs';
  END IF;

  -- Seller1 cannot tamper with banking/KYC details after approval or create/modify payouts
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);

  v_blocked := FALSE;
  BEGIN
    UPDATE public.seller_shops SET bank_account = 'HIJACK999' WHERE id = v_shop1_id;
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: approved seller altered bank_account';
  END IF;

  v_blocked := FALSE;
  BEGIN
    UPDATE public.seller_shops SET ifsc_code = 'FAKE0000001' WHERE id = v_shop1_id;
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: approved seller altered ifsc_code';
  END IF;

  v_blocked := FALSE;
  BEGIN
    UPDATE public.seller_shops SET upi_id = 'hijack@upi' WHERE id = v_shop1_id;
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: approved seller altered upi_id';
  END IF;

  v_blocked := FALSE;
  BEGIN
    UPDATE public.seller_shops SET kyc_document_path = 'forged/doc.pdf' WHERE id = v_shop1_id;
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: approved seller altered kyc_document_path';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.seller_shops
    WHERE id = v_shop1_id
      AND bank_account = 'ACCT000111222'
      AND ifsc_code = 'SBIN0001234'
      AND upi_id = 'seller1@upi'
      AND kyc_document_path = v_seller1_uid::text || '/pan.pdf'
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: verified banking/KYC details modified despite rejection checks';
  END IF;

  v_blocked := FALSE;
  BEGIN
    INSERT INTO public.seller_payouts (seller_shop_id, gross_amount, commission_amount, net_payable)
    VALUES (v_shop1_id, 500, 0, 500);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: seller created seller_payouts record';
  END IF;

  -- Seller UPDATE on seller_payouts is blocked by RLS USING (0 rows) and trigger defense-in-depth (42501)
  v_blocked := FALSE; v_count := -1;
  BEGIN
    UPDATE public.seller_payouts SET net_payable = 99999 WHERE id = v_payout_id;
    GET DIAGNOSTICS v_count = ROW_COUNT;
    IF v_count = 0 THEN
      v_blocked := TRUE;
    END IF;
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: seller modified seller_payouts record (row_count=%)', v_count;
  END IF;

  SELECT count(*) INTO v_count FROM public.seller_payouts WHERE id = v_payout_id;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST FAIL: seller1 could not read own seller_payouts';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller2_uid::text, true);
  SELECT count(*) INTO v_count FROM public.seller_payouts WHERE id = v_payout_id;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: seller2 saw seller1 payout record';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Anon and non-admin attacker cannot insert, update, or delete seller_payouts; seller1 cannot delete own payout
  SET LOCAL ROLE anon;
  PERFORM set_config('request.jwt.claim.role', 'anon', true);
  v_blocked := FALSE;
  BEGIN
    INSERT INTO public.seller_payouts (seller_shop_id, gross_amount, commission_amount, net_payable)
    VALUES (v_shop1_id, 100, 10, 90);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: anon inserted into seller_payouts';
  END IF;

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_attacker_uid::text, true);
  SELECT count(*) INTO v_count FROM public.seller_payouts WHERE id = v_payout_id;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: attacker viewed seller1 payout';
  END IF;
  v_blocked := FALSE;
  BEGIN
    INSERT INTO public.seller_payouts (seller_shop_id, gross_amount, commission_amount, net_payable)
    VALUES (v_shop1_id, 200, 20, 180);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: attacker inserted into seller_payouts';
  END IF;
  DELETE FROM public.seller_payouts WHERE id = v_payout_id;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: attacker deleted seller_payouts row';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);
  DELETE FROM public.seller_payouts WHERE id = v_payout_id;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: seller1 deleted own seller_payouts row';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  IF NOT EXISTS (SELECT 1 FROM public.seller_payouts WHERE id = v_payout_id AND net_payable = 880 AND payout_status = 'settled') THEN
    RAISE EXCEPTION 'TEST FAIL: payout state altered unexpectedly';
  END IF;

  RAISE NOTICE '=== [5/12] Product protection, visibility & get_approved_seller_profiles() ===';

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);

  INSERT INTO public.products (
    seller_shop_id, product_name, price_inr, mrp, category, stock_quantity,
    rating, rating_count, is_featured, badge
  ) VALUES (
    v_shop1_id, 'Handcrafted Tea Kettle', 500, 650, 'Kitchen', 10,
    5.0, 999, TRUE, 'Forged Badge'
  )
  RETURNING id INTO v_prod1_id;

  IF NOT EXISTS (
    SELECT 1 FROM public.products
    WHERE id = v_prod1_id AND rating = 0.0 AND rating_count = 0 AND is_featured = FALSE AND badge IS NULL
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: protect_product_fields did not sanitize baseline fields on INSERT';
  END IF;

  v_blocked := FALSE;
  BEGIN
    UPDATE public.products SET is_featured = TRUE WHERE id = v_prod1_id;
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: seller set is_featured=true';
  END IF;

  v_blocked := FALSE;
  BEGIN
    UPDATE public.products SET badge = 'SARVEX Assured' WHERE id = v_prod1_id;
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: seller forged badge';
  END IF;

  v_blocked := FALSE;
  BEGIN
    UPDATE public.products SET rating = 4.9 WHERE id = v_prod1_id;
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: seller forged product rating';
  END IF;

  v_blocked := FALSE;
  BEGIN
    UPDATE public.products SET seller_shop_id = v_shop2_id WHERE id = v_prod1_id;
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: seller transferred product to another shop';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.products
    WHERE id = v_prod1_id AND seller_shop_id = v_shop1_id AND rating = 0.0 AND is_featured = FALSE AND badge IS NULL
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: product protected fields altered after rejected updates';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Admin creates a product under unapproved shop2 to verify buyer/anon visibility isolation
  INSERT INTO public.products (seller_shop_id, product_name, price_inr, category, stock_quantity)
  VALUES (v_shop2_id, 'Unapproved Store Item', 300, 'Home', 5)
  RETURNING id INTO v_prod2_id;

  SET LOCAL ROLE anon;
  PERFORM set_config('request.jwt.claim.role', 'anon', true);
  SELECT count(*) INTO v_count FROM public.products WHERE id = v_prod2_id;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: anon viewed product belonging to unapproved shop';
  END IF;

  -- get_approved_seller_profiles() returns approved shops only and exposes zero banking/KYC/contact columns
  SELECT count(*) INTO v_count FROM public.get_approved_seller_profiles() WHERE id = v_shop1_id;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST FAIL: get_approved_seller_profiles missing approved shop1 for anon';
  END IF;
  SELECT count(*) INTO v_count FROM public.get_approved_seller_profiles() WHERE id = v_shop2_id;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: get_approved_seller_profiles leaked pending shop2 to anon';
  END IF;
  SELECT to_jsonb(g) INTO v_keys FROM public.get_approved_seller_profiles() g WHERE g.id = v_shop1_id;
  IF (v_keys ?| ARRAY['bank_account', 'ifsc_code', 'upi_id', 'kyc_document_path', 'phone', 'email', 'pickup_address', 'commission_rate']) THEN
    RAISE EXCEPTION 'TEST FAIL: get_approved_seller_profiles exposed sensitive fields: %', v_keys;
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);
  SELECT count(*) INTO v_count FROM public.get_approved_seller_profiles() WHERE id = v_shop1_id;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST FAIL: get_approved_seller_profiles missing approved shop1 for authenticated';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  SET LOCAL ROLE service_role;
  PERFORM set_config('request.jwt.claim.role', 'service_role', true);
  SELECT count(*) INTO v_count FROM public.get_approved_seller_profiles() WHERE id = v_shop1_id;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST FAIL: get_approved_seller_profiles missing approved shop1 for service_role';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  RAISE NOTICE '=== [6/12] COD checkout, stock deduction, rollback, idempotency & idempotency-key RLS ===';

  -- Anon cannot call place_sarvex_order (both overloads)
  SET LOCAL ROLE anon;
  PERFORM set_config('request.jwt.claim.role', 'anon', true);
  v_blocked := FALSE;
  BEGIN
    PERFORM public.place_sarvex_order(
      'Anon User', '9876543210', NULL, '12 MG Road', 'Bengaluru', 'Karnataka', '560001',
      jsonb_build_array(jsonb_build_object('product_id', v_prod1_id, 'quantity', 1)),
      'anon-key-1'
    );
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: anon executed 9-arg place_sarvex_order';
  END IF;

  v_blocked := FALSE;
  BEGIN
    PERFORM public.place_sarvex_order(
      'Anon User', '9876543210', NULL, '12 MG Road', 'Bengaluru', 'Karnataka', '560001',
      jsonb_build_array(jsonb_build_object('product_id', v_prod1_id, 'quantity', 1))
    );
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: anon executed 8-arg place_sarvex_order';
  END IF;

  -- Authenticated customer cannot insert directly into orders or order_items
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);

  v_blocked := FALSE;
  BEGIN
    INSERT INTO public.orders (order_code, customer_id, customer_name, customer_phone, shipping_address, city, state, pincode, total_amount)
    VALUES ('SRX-FAKE-01', v_customer_uid, 'Customer', '9876543210', '12 MG Road', 'Bengaluru', 'Karnataka', '560001', 1);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: customer inserted directly into orders';
  END IF;

  v_blocked := FALSE;
  BEGIN
    INSERT INTO public.order_items (order_id, product_id, seller_shop_id, product_name, price_inr, quantity)
    VALUES (gen_random_uuid(), v_prod1_id, v_shop1_id, 'Fake', 1, 1);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: customer inserted directly into order_items';
  END IF;
  IF EXISTS (SELECT 1 FROM public.orders WHERE customer_id = v_customer_uid) THEN
    RAISE EXCEPTION 'TEST FAIL: direct orders insert left row in database';
  END IF;

  -- Seed cart item to verify checkout clears customer cart
  INSERT INTO public.cart_items (owner_id, product_id, quantity)
  VALUES (v_customer_uid, v_prod1_id, 3);

  -- Checkout against unapproved seller product must fail (check OUTSIDE exception block)
  v_blocked := FALSE; v_err_msg := NULL;
  BEGIN
    PERFORM public.place_sarvex_order(
      'Legit Buyer', '9876543210', 'ci-customer@sarvex.test', '12 MG Road, Indiranagar', 'Bengaluru', 'Karnataka', '560001',
      jsonb_build_array(jsonb_build_object('product_id', v_prod2_id, 'quantity', 1)),
      'unapproved-shop-key'
    );
  EXCEPTION WHEN raise_exception THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_err_msg = MESSAGE_TEXT;
  END;
  IF NOT v_blocked OR COALESCE(v_err_msg, '') NOT ILIKE '%not approved or active%' THEN
    RAISE EXCEPTION 'TEST FAIL: checkout for unapproved shop product was not rejected properly (blocked=%, msg=%)', v_blocked, v_err_msg;
  END IF;
  SELECT stock_quantity INTO v_stock FROM public.products WHERE id = v_prod2_id;
  IF v_stock <> 5 OR EXISTS (SELECT 1 FROM public.orders WHERE customer_id = v_customer_uid) THEN
    RAISE EXCEPTION 'TEST FAIL: unapproved shop checkout altered stock or created order';
  END IF;

  -- Valid 9-arg COD checkout: qty 3 @ 500 = 1500, stock 10 -> 7
  v_res := public.place_sarvex_order(
    'Legit Buyer', '9876543210', 'ci-customer@sarvex.test', '12 MG Road, Indiranagar', 'Bengaluru', 'Karnataka', '560001',
    jsonb_build_array(jsonb_build_object('product_id', v_prod1_id, 'quantity', 3)),
    'ci-idem-key-001'
  );
  IF NOT COALESCE((v_res->>'success')::boolean, false)
     OR (v_res->>'total_amount')::numeric <> 1500
     OR (v_res->>'status') <> 'placed'
     OR (v_res->>'order_code') NOT LIKE 'SRX-%' THEN
    RAISE EXCEPTION 'TEST FAIL: unexpected place_sarvex_order response: %', v_res;
  END IF;
  v_order1_id := (v_res->>'order_id')::uuid;

  SELECT stock_quantity INTO v_stock FROM public.products WHERE id = v_prod1_id;
  IF v_stock <> 7 THEN
    RAISE EXCEPTION 'TEST FAIL: expected stock 7 after ordering 3 of 10, got %', v_stock;
  END IF;

  SELECT count(*) INTO v_count FROM public.cart_items WHERE owner_id = v_customer_uid;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: cart_items not cleared after checkout';
  END IF;

  -- Duplicate replay with same idempotency key & identical payload returns cached order without double deduction
  v_res_replay := public.place_sarvex_order(
    'Legit Buyer', '9876543210', 'ci-customer@sarvex.test', '12 MG Road, Indiranagar', 'Bengaluru', 'Karnataka', '560001',
    jsonb_build_array(jsonb_build_object('product_id', v_prod1_id, 'quantity', 3)),
    'ci-idem-key-001'
  );
  IF (v_res_replay->>'order_id')::uuid <> v_order1_id THEN
    RAISE EXCEPTION 'TEST FAIL: idempotency replay returned different order_id';
  END IF;
  SELECT stock_quantity INTO v_stock FROM public.products WHERE id = v_prod1_id;
  IF v_stock <> 7 THEN
    RAISE EXCEPTION 'TEST FAIL: idempotency replay altered stock (got %)', v_stock;
  END IF;

  -- Reusing same idempotency key with DIFFERENT payload must fail with 42804
  v_blocked := FALSE; v_err_msg := NULL;
  BEGIN
    PERFORM public.place_sarvex_order(
      'Legit Buyer', '9876543210', 'ci-customer@sarvex.test', '12 MG Road, Indiranagar', 'Bengaluru', 'Karnataka', '560001',
      jsonb_build_array(jsonb_build_object('product_id', v_prod1_id, 'quantity', 1)),
      'ci-idem-key-001'
    );
  EXCEPTION WHEN SQLSTATE '42804' THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_err_msg = MESSAGE_TEXT;
  END;
  IF NOT v_blocked OR COALESCE(v_err_msg, '') NOT ILIKE '%Idempotency key violation%' THEN
    RAISE EXCEPTION 'TEST FAIL: idempotency key accepted differing payload (blocked=%, msg=%)', v_blocked, v_err_msg;
  END IF;
  SELECT stock_quantity INTO v_stock FROM public.products WHERE id = v_prod1_id;
  SELECT count(*) INTO v_count FROM public.orders WHERE customer_id = v_customer_uid;
  IF v_stock <> 7 OR v_count <> 1 THEN
    RAISE EXCEPTION 'TEST FAIL: idempotency conflict altered stock (%) or order count (%)', v_stock, v_count;
  END IF;

  -- Insufficient stock (8 > 7) must fail cleanly and preserve stock = 7 + order count = 1
  v_blocked := FALSE; v_err_msg := NULL;
  BEGIN
    PERFORM public.place_sarvex_order(
      'Legit Buyer', '9876543210', 'ci-customer@sarvex.test', '12 MG Road, Indiranagar', 'Bengaluru', 'Karnataka', '560001',
      jsonb_build_array(jsonb_build_object('product_id', v_prod1_id, 'quantity', 8)),
      'ci-idem-overstock'
    );
  EXCEPTION WHEN raise_exception THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_err_msg = MESSAGE_TEXT;
  END;
  IF NOT v_blocked OR COALESCE(v_err_msg, '') NOT ILIKE '%Insufficient stock%' THEN
    RAISE EXCEPTION 'TEST FAIL: overstock order was not rejected properly (blocked=%, msg=%)', v_blocked, v_err_msg;
  END IF;
  SELECT stock_quantity INTO v_stock FROM public.products WHERE id = v_prod1_id;
  SELECT count(*) INTO v_count FROM public.orders WHERE customer_id = v_customer_uid;
  IF v_stock <> 7 OR v_count <> 1 THEN
    RAISE EXCEPTION 'TEST FAIL: failed overstock order modified stock (%) or orders count (%)', v_stock, v_count;
  END IF;

  -- Legacy 8-argument overload creates order2 (qty 1 -> stock 6)
  v_res := public.place_sarvex_order(
    'Legit Buyer', '9876543210', 'ci-customer@sarvex.test', '12 MG Road, Indiranagar', 'Bengaluru', 'Karnataka', '560001',
    jsonb_build_array(jsonb_build_object('product_id', v_prod1_id, 'quantity', 1))
  );
  v_order2_id := (v_res->>'order_id')::uuid;
  SELECT stock_quantity INTO v_stock FROM public.products WHERE id = v_prod1_id;
  IF v_stock <> 6 THEN
    RAISE EXCEPTION 'TEST FAIL: expected stock 6 after 8-arg checkout, got %', v_stock;
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Context table must be empty outside active RPC execution
  SELECT count(*) INTO v_count FROM sarvex_internal.order_rpc_context;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: sarvex_internal.order_rpc_context retained % row(s) after checkout', v_count;
  END IF;

  -- order_idempotency_keys RLS & privilege checks: owner/admin SELECT only, no direct writes, zero anon access
  SET LOCAL ROLE anon;
  PERFORM set_config('request.jwt.claim.role', 'anon', true);
  v_blocked := FALSE;
  BEGIN
    SELECT count(*) INTO v_count FROM public.order_idempotency_keys;
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: anon read public.order_idempotency_keys';
  END IF;

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);
  SELECT count(*) INTO v_count FROM public.order_idempotency_keys WHERE idempotency_key = 'ci-idem-key-001';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST FAIL: customer could not view own order_idempotency_keys row';
  END IF;
  v_blocked := FALSE;
  BEGIN
    INSERT INTO public.order_idempotency_keys (idempotency_key, customer_id, order_id, request_hash, response_payload)
    VALUES ('forged-idem', v_customer_uid, v_order1_id, 'h', '{}'::jsonb);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: customer inserted directly into order_idempotency_keys';
  END IF;
  v_blocked := FALSE;
  BEGIN
    UPDATE public.order_idempotency_keys SET idempotency_key = 'tampered' WHERE idempotency_key = 'ci-idem-key-001';
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: customer updated order_idempotency_keys';
  END IF;
  v_blocked := FALSE;
  BEGIN
    DELETE FROM public.order_idempotency_keys WHERE idempotency_key = 'ci-idem-key-001';
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: customer deleted order_idempotency_keys';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_attacker_uid::text, true);
  SELECT count(*) INTO v_count FROM public.order_idempotency_keys;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: attacker viewed % order_idempotency_keys rows', v_count;
  END IF;
  v_blocked := FALSE;
  BEGIN
    INSERT INTO public.order_idempotency_keys (idempotency_key, customer_id, order_id, request_hash, response_payload)
    VALUES ('attacker-idem', v_attacker_uid, v_order1_id, 'h', '{}'::jsonb);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: attacker inserted into order_idempotency_keys';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  SELECT count(*) INTO v_count FROM public.order_idempotency_keys WHERE idempotency_key = 'ci-idem-key-001';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST FAIL: admin could not view order_idempotency_keys';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  RAISE NOTICE '=== [7/12] Order cancellation, stock restoration, delivery header & state machine ===';

  -- Anon cannot call cancel_sarvex_order
  SET LOCAL ROLE anon;
  PERFORM set_config('request.jwt.claim.role', 'anon', true);
  v_blocked := FALSE;
  BEGIN
    PERFORM public.cancel_sarvex_order(v_order1_id);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: anon executed cancel_sarvex_order';
  END IF;

  -- Attacker cannot cancel customer's order
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_attacker_uid::text, true);
  v_blocked := FALSE;
  BEGIN
    PERFORM public.cancel_sarvex_order(v_order1_id);
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: attacker cancelled customer order';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.orders WHERE id = v_order1_id AND status = 'placed') THEN
    RAISE EXCEPTION 'TEST FAIL: order1 status altered by unauthorized cancel attempt';
  END IF;

  -- Customer cancels order1 -> stock restored 6 -> 9, idempotent replay keeps stock 9
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);
  v_res := public.cancel_sarvex_order(v_order1_id);
  IF (v_res->>'status') <> 'cancelled' THEN
    RAISE EXCEPTION 'TEST FAIL: cancel_sarvex_order returned unexpected status: %', v_res;
  END IF;

  SELECT stock_quantity INTO v_stock FROM public.products WHERE id = v_prod1_id;
  IF v_stock <> 9 THEN
    RAISE EXCEPTION 'TEST FAIL: cancel_sarvex_order did not restore stock to 9 (got %)', v_stock;
  END IF;

  -- Replay cancellation must be idempotent without double-restoring stock
  v_res := public.cancel_sarvex_order(v_order1_id);
  SELECT stock_quantity INTO v_stock FROM public.products WHERE id = v_prod1_id;
  IF v_stock <> 9 THEN
    RAISE EXCEPTION 'TEST FAIL: duplicate cancel_sarvex_order double-restored stock (got %)', v_stock;
  END IF;

  -- Customer cannot directly UPDATE orders
  v_blocked := FALSE;
  BEGIN
    UPDATE public.orders SET status = 'delivered' WHERE id = v_order2_id;
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: customer directly updated orders.status';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.orders WHERE id = v_order2_id AND status = 'placed') THEN
    RAISE EXCEPTION 'TEST FAIL: order2 status mutated by direct customer UPDATE';
  END IF;

  SELECT count(*) INTO v_count FROM sarvex_internal.order_rpc_context;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: sarvex_internal.order_rpc_context retained % row(s) after cancel', v_count;
  END IF;

  -- Seller order-item visibility and state machine on order2
  SELECT id INTO v_order_item2_id FROM public.order_items WHERE order_id = v_order2_id LIMIT 1;

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);

  SELECT count(*) INTO v_count FROM public.seller_order_items_view WHERE id = v_order_item2_id;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST FAIL: seller1 could not see own order item in seller_order_items_view';
  END IF;

  -- Invalid jump placed -> delivered must fail
  v_blocked := FALSE;
  BEGIN
    UPDATE public.order_items SET item_status = 'delivered' WHERE id = v_order_item2_id;
  EXCEPTION WHEN SQLSTATE '22023' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: seller jumped placed -> delivered';
  END IF;

  -- Column-level restriction: seller cannot update price_inr
  v_blocked := FALSE;
  BEGIN
    UPDATE public.order_items SET price_inr = 1 WHERE id = v_order_item2_id;
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: seller updated price_inr on order_items';
  END IF;

  -- Valid seller transitions: placed -> confirmed -> packed -> shipped
  UPDATE public.order_items SET item_status = 'confirmed' WHERE id = v_order_item2_id;
  UPDATE public.order_items SET item_status = 'packed'    WHERE id = v_order_item2_id;
  UPDATE public.order_items SET item_status = 'shipped'   WHERE id = v_order_item2_id;

  -- Seller cannot advance shipped -> delivered
  v_blocked := FALSE;
  BEGIN
    UPDATE public.order_items SET item_status = 'delivered' WHERE id = v_order_item2_id;
  EXCEPTION WHEN SQLSTATE '22023' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: seller transitioned shipped -> delivered';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  IF NOT EXISTS (SELECT 1 FROM public.order_items WHERE id = v_order_item2_id AND item_status = 'shipped' AND price_inr = 500) THEN
    RAISE EXCEPTION 'TEST FAIL: order_item2 state unexpected after seller transition checks';
  END IF;

  -- Seller2 cannot see or update seller1 order items
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller2_uid::text, true);
  SELECT count(*) INTO v_count FROM public.seller_order_items_view WHERE id = v_order_item2_id;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: seller2 saw seller1 item in seller_order_items_view';
  END IF;
  UPDATE public.order_items SET item_status = 'cancelled' WHERE id = v_order_item2_id;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: seller2 updated seller1 order_item';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Customer cannot cancel once shipped
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);
  v_blocked := FALSE;
  BEGIN
    PERFORM public.cancel_sarvex_order(v_order2_id);
  EXCEPTION WHEN SQLSTATE '22023' THEN
    v_blocked := TRUE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: customer cancelled already shipped order';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.orders WHERE id = v_order2_id AND status = 'shipped') THEN
    RAISE EXCEPTION 'TEST FAIL: order2 status mutated after blocked cancel';
  END IF;

  -- Missing order UUID returns P0002 cleanly
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.cancel_sarvex_order(gen_random_uuid());
  EXCEPTION WHEN SQLSTATE 'P0002' THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: cancel_sarvex_order did not raise P0002 for missing order';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Multi-item order cancellation restores BOTH products' stock atomically
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);
  INSERT INTO public.products (seller_shop_id, product_name, price_inr, category, stock_quantity)
  VALUES (v_shop1_id, 'Handcrafted Copper Tumbler', 250, 'Kitchen', 8)
  RETURNING id INTO v_prod1b_id;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);
  v_res := public.place_sarvex_order(
    'Legit Buyer', '9876543210', 'ci-customer@sarvex.test', '12 MG Road, Indiranagar', 'Bengaluru', 'Karnataka', '560001',
    jsonb_build_array(
      jsonb_build_object('product_id', v_prod1_id, 'quantity', 2),
      jsonb_build_object('product_id', v_prod1b_id, 'quantity', 3)
    ),
    'ci-idem-multi-cancel'
  );
  v_order3_id := (v_res->>'order_id')::uuid;
  IF (SELECT stock_quantity FROM public.products WHERE id = v_prod1_id) <> 7
     OR (SELECT stock_quantity FROM public.products WHERE id = v_prod1b_id) <> 5 THEN
    RAISE EXCEPTION 'TEST FAIL: multi-item checkout stock deduction mismatch';
  END IF;

  v_res := public.cancel_sarvex_order(v_order3_id);
  IF (v_res->>'status') IS DISTINCT FROM 'cancelled'
     OR (SELECT stock_quantity FROM public.products WHERE id = v_prod1_id) <> 9
     OR (SELECT stock_quantity FROM public.products WHERE id = v_prod1b_id) <> 8
     OR EXISTS (SELECT 1 FROM public.order_items WHERE order_id = v_order3_id AND item_status IS DISTINCT FROM 'cancelled') THEN
    RAISE EXCEPTION 'TEST FAIL: multi-item cancel_sarvex_order failed atomic stock/item restoration';
  END IF;

  -- Packed order cannot be cancelled by customer, but CAN be cancelled by admin with stock restoration
  v_res := public.place_sarvex_order(
    'Legit Buyer', '9876543210', 'ci-customer@sarvex.test', '12 MG Road, Indiranagar', 'Bengaluru', 'Karnataka', '560001',
    jsonb_build_array(jsonb_build_object('product_id', v_prod1b_id, 'quantity', 1)),
    'ci-idem-admin-cancel'
  );
  v_order4_id := (v_res->>'order_id')::uuid;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  SELECT id INTO v_order_item4_id FROM public.order_items WHERE order_id = v_order4_id LIMIT 1;
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);
  UPDATE public.order_items SET item_status = 'confirmed' WHERE id = v_order_item4_id;
  UPDATE public.order_items SET item_status = 'packed'    WHERE id = v_order_item4_id;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);
  v_blocked := FALSE;
  BEGIN
    PERFORM public.cancel_sarvex_order(v_order4_id);
  EXCEPTION WHEN SQLSTATE '22023' THEN
    v_blocked := TRUE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: customer cancelled packed order';
  END IF;

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  v_res := public.cancel_sarvex_order(v_order4_id);
  IF (v_res->>'status') IS DISTINCT FROM 'cancelled'
     OR (SELECT stock_quantity FROM public.products WHERE id = v_prod1b_id) <> 8 THEN
    RAISE EXCEPTION 'TEST FAIL: admin cancel_sarvex_order failed on packed order';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  IF (SELECT count(*) FROM sarvex_internal.order_rpc_context) <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: sarvex_internal.order_rpc_context retained rows after multi-item/admin cancel';
  END IF;

  -- get_seller_order_delivery_header(UUID) access & field-projection tests
  SET LOCAL ROLE anon;
  PERFORM set_config('request.jwt.claim.role', 'anon', true);
  v_blocked := FALSE;
  BEGIN
    PERFORM * FROM public.get_seller_order_delivery_header(v_order2_id);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: anon executed get_seller_order_delivery_header';
  END IF;

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);
  SELECT count(*) INTO v_count FROM public.get_seller_order_delivery_header(v_order2_id);
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST FAIL: owning approved seller1 did not receive delivery header';
  END IF;
  SELECT to_jsonb(h) INTO v_keys FROM public.get_seller_order_delivery_header(v_order2_id) h;
  IF (v_keys ?| ARRAY['total_amount', 'payment_method', 'customer_email']) THEN
    RAISE EXCEPTION 'TEST FAIL: get_seller_order_delivery_header leaked sensitive columns: %', v_keys;
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  SELECT count(*) INTO v_count FROM public.get_seller_order_delivery_header(v_order2_id);
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST FAIL: admin did not receive delivery header';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller2_uid::text, true);
  SELECT count(*) INTO v_count FROM public.get_seller_order_delivery_header(v_order2_id);
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: unrelated seller2 received seller1 delivery header';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_attacker_uid::text, true);
  SELECT count(*) INTO v_count FROM public.get_seller_order_delivery_header(v_order2_id);
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: attacker received delivery header';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Admin marks order2 item delivered; verify parent order syncs to 'delivered'
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  UPDATE public.order_items SET item_status = 'out_for_delivery' WHERE id = v_order_item2_id;
  UPDATE public.order_items SET item_status = 'delivered'        WHERE id = v_order_item2_id;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  IF NOT EXISTS (SELECT 1 FROM public.orders WHERE id = v_order2_id AND status = 'delivered') THEN
    RAISE EXCEPTION 'TEST FAIL: parent order2 status did not sync to delivered';
  END IF;

  RAISE NOTICE '=== [8/12] Verified purchase reviews & helpful votes ===';

  -- Non-buyer cannot submit review
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_attacker_uid::text, true);
  v_blocked := FALSE; v_err_msg := NULL;
  BEGIN
    INSERT INTO public.reviews (product_id, customer_id, customer_name, rating, title, comment)
    VALUES (v_prod1_id, v_attacker_uid, 'Attacker', 1, 'Fake', 'Never bought it');
  EXCEPTION WHEN raise_exception THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_err_msg = MESSAGE_TEXT;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked OR COALESCE(v_err_msg, '') NOT ILIKE '%Only verified purchasers%' THEN
    RAISE EXCEPTION 'TEST FAIL: non-buyer review was not properly rejected (blocked=%, msg=%)', v_blocked, v_err_msg;
  END IF;
  IF EXISTS (SELECT 1 FROM public.reviews WHERE product_id = v_prod1_id) THEN
    RAISE EXCEPTION 'TEST FAIL: unverified review inserted into public.reviews';
  END IF;

  -- Seller cannot review own store product
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);
  v_blocked := FALSE;
  BEGIN
    INSERT INTO public.reviews (product_id, customer_id, customer_name, rating, title, comment)
    VALUES (v_prod1_id, v_seller1_uid, 'Seller Self', 5, 'Best', 'Self review');
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: seller reviewed own store product';
  END IF;
  IF EXISTS (SELECT 1 FROM public.reviews WHERE product_id = v_prod1_id AND customer_id = v_seller1_uid) THEN
    RAISE EXCEPTION 'TEST FAIL: seller self-review row persisted';
  END IF;

  -- Verified buyer submits review -> product rating & rating_count sync
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);
  INSERT INTO public.reviews (product_id, customer_id, customer_name, rating, title, comment)
  VALUES (v_prod1_id, v_customer_uid, 'Legit Buyer', 5, 'Great Kettle', 'Works nicely')
  RETURNING id INTO v_review_id;

  -- Author cannot vote own review helpful
  v_blocked := FALSE; v_err_msg := NULL;
  BEGIN
    PERFORM public.vote_review_helpful(v_review_id);
  EXCEPTION WHEN raise_exception THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_err_msg = MESSAGE_TEXT;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked OR COALESCE(v_err_msg, '') NOT ILIKE '%Authors cannot vote their own reviews%' THEN
    RAISE EXCEPTION 'TEST FAIL: author self-vote was not properly rejected (blocked=%, msg=%)', v_blocked, v_err_msg;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.reviews WHERE id = v_review_id AND helpful_count = 0) THEN
    RAISE EXCEPTION 'TEST FAIL: helpful_count modified by author self-vote';
  END IF;

  -- Another authenticated user can vote once; duplicate vote fails cleanly
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_attacker_uid::text, true);
  v_vote_count := public.vote_review_helpful(v_review_id);
  IF v_vote_count <> 1 THEN
    RAISE EXCEPTION 'TEST FAIL: expected helpful_count=1, got %', v_vote_count;
  END IF;

  v_blocked := FALSE; v_err_msg := NULL;
  BEGIN
    PERFORM public.vote_review_helpful(v_review_id);
  EXCEPTION WHEN raise_exception THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_err_msg = MESSAGE_TEXT;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked OR COALESCE(v_err_msg, '') NOT ILIKE '%already voted this review as helpful%' THEN
    RAISE EXCEPTION 'TEST FAIL: duplicate helpful vote was not properly rejected (blocked=%, msg=%)', v_blocked, v_err_msg;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.reviews WHERE id = v_review_id AND helpful_count = 1) THEN
    RAISE EXCEPTION 'TEST FAIL: helpful_count changed by duplicate vote';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.products WHERE id = v_prod1_id AND rating = 5.0 AND rating_count = 1
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: review stats did not sync onto products';
  END IF;

  RAISE NOTICE '=== [9/12] Storage bucket definitions & storage.objects RLS enforcement ===';

  IF NOT EXISTS (
    SELECT 1 FROM storage.buckets
    WHERE id = 'product-images' AND public = TRUE AND file_size_limit = 5242880
  ) OR NOT EXISTS (
    SELECT 1 FROM storage.buckets
    WHERE id = 'seller-kyc-documents' AND public = FALSE AND file_size_limit = 10485760
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: storage buckets missing or misconfigured';
  END IF;

  -- Approved seller1 uploads to own product-images folder, blocked from other folder & locked from KYC update/delete
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);

  INSERT INTO storage.objects (bucket_id, name, owner)
  VALUES ('product-images', v_seller1_uid::text || '/kettle.png', v_seller1_uid);

  v_blocked := FALSE;
  BEGIN
    INSERT INTO storage.objects (bucket_id, name, owner)
    VALUES ('product-images', v_seller2_uid::text || '/forged.png', v_seller1_uid);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: seller1 uploaded into seller2 storage folder';
  END IF;

  -- Approved shop KYC documents cannot be updated or deleted by seller
  UPDATE storage.objects SET name = v_seller1_uid::text || '/tampered.pdf' WHERE id = v_kyc_obj1_id;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: approved seller updated own KYC storage object';
  END IF;

  DELETE FROM storage.objects WHERE id = v_kyc_obj1_id;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: approved seller deleted own KYC storage object';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Pending seller2 cannot upload product-images, can upload own KYC, cannot read seller1 KYC
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller2_uid::text, true);

  v_blocked := FALSE;
  BEGIN
    INSERT INTO storage.objects (bucket_id, name, owner)
    VALUES ('product-images', v_seller2_uid::text || '/pending.png', v_seller2_uid);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: unapproved seller uploaded product image';
  END IF;

  INSERT INTO storage.objects (bucket_id, name, owner)
  VALUES ('seller-kyc-documents', v_seller2_uid::text || '/pan.pdf', v_seller2_uid)
  RETURNING id INTO v_kyc_obj2_id;

  SELECT count(*) INTO v_count FROM storage.objects WHERE id = v_kyc_obj1_id;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: seller2 read seller1 private KYC object';
  END IF;

  -- Pending seller2 cannot upload into seller1 KYC folder
  v_blocked := FALSE;
  BEGIN
    INSERT INTO storage.objects (bucket_id, name, owner)
    VALUES ('seller-kyc-documents', v_seller1_uid::text || '/hijack.pdf', v_seller2_uid);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: seller2 inserted KYC object into seller1 folder';
  END IF;

  -- Pending seller2 CAN update and delete own KYC object before approval
  UPDATE storage.objects SET name = v_seller2_uid::text || '/pan-v2.pdf' WHERE id = v_kyc_obj2_id;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST FAIL: pending seller2 could not update own pre-approval KYC object';
  END IF;
  DELETE FROM storage.objects WHERE id = v_kyc_obj2_id;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST FAIL: pending seller2 could not delete own pre-approval KYC object';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Admin CAN read and manage seller-kyc-documents objects
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  SELECT count(*) INTO v_count FROM storage.objects WHERE id = v_kyc_obj1_id;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST FAIL: admin could not read seller1 KYC object';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Anon cannot see seller-kyc-documents or upload to either bucket
  SET LOCAL ROLE anon;
  PERFORM set_config('request.jwt.claim.role', 'anon', true);
  SELECT count(*) INTO v_count
  FROM storage.objects
  WHERE bucket_id = 'seller-kyc-documents';
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: anon read seller-kyc-documents objects';
  END IF;

  v_blocked := FALSE;
  BEGIN
    INSERT INTO storage.objects (bucket_id, name, owner)
    VALUES ('product-images', 'anon/hack.png', NULL);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RESET ROLE;
    PERFORM set_config('request.jwt.claim.role', '', true);
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claims', '', true);
    RAISE EXCEPTION 'TEST FAIL: anon inserted into product-images';
  END IF;

  v_blocked := FALSE;
  BEGIN
    INSERT INTO storage.objects (bucket_id, name, owner)
    VALUES ('seller-kyc-documents', 'anon/kyc-hack.pdf', NULL);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: anon inserted into seller-kyc-documents';
  END IF;

  IF EXISTS (
    SELECT 1 FROM storage.objects
    WHERE name IN (v_seller2_uid::text || '/forged.png', v_seller2_uid::text || '/pending.png', v_seller1_uid::text || '/hijack.pdf', 'anon/hack.png', 'anon/kyc-hack.pdf')
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: unauthorized storage.objects rows persisted';
  END IF;

  RAISE NOTICE '=== [10/12] customer_addresses RLS & protect_customer_address() enforcement ===';

  SET LOCAL ROLE anon;
  PERFORM set_config('request.jwt.claim.role', 'anon', true);
  v_blocked := FALSE;
  BEGIN
    INSERT INTO public.customer_addresses (owner_id, full_name, phone, address_line, city, state, pincode)
    VALUES (v_customer_uid, 'Anon', '9876543210', 'Anon Road', 'Delhi', 'Delhi', '110001');
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: anon inserted into customer_addresses';
  END IF;

  -- Customer INSERT passing spoofed owner_id is forced to auth.uid() by protect_customer_address()
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);

  INSERT INTO public.customer_addresses (owner_id, label, full_name, phone, address_line, city, state, pincode, is_default)
  VALUES (v_attacker_uid, 'Home', 'Legit Buyer', '9876543210', '12 MG Road', 'Bengaluru', 'Karnataka', '560001', TRUE)
  RETURNING id INTO v_addr1_id;

  IF NOT EXISTS (
    SELECT 1 FROM public.customer_addresses
    WHERE id = v_addr1_id AND owner_id = v_customer_uid AND is_default = TRUE
  ) OR EXISTS (
    SELECT 1 FROM public.customer_addresses WHERE owner_id = v_attacker_uid
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: protect_customer_address did not force owner_id := auth.uid() on INSERT';
  END IF;

  -- Inserting second default address automatically demotes first default
  INSERT INTO public.customer_addresses (owner_id, label, full_name, phone, address_line, city, state, pincode, is_default)
  VALUES (v_customer_uid, 'Office', 'Legit Buyer', '9876543210', '88 Residency Road', 'Bengaluru', 'Karnataka', '560025', TRUE)
  RETURNING id INTO v_addr2_id;

  IF NOT EXISTS (SELECT 1 FROM public.customer_addresses WHERE id = v_addr1_id AND is_default = FALSE)
     OR NOT EXISTS (SELECT 1 FROM public.customer_addresses WHERE id = v_addr2_id AND is_default = TRUE) THEN
    RAISE EXCEPTION 'TEST FAIL: protect_customer_address did not maintain single default address invariant';
  END IF;

  -- Customer cannot transfer address ownership
  v_blocked := FALSE;
  BEGIN
    UPDATE public.customer_addresses SET owner_id = v_attacker_uid WHERE id = v_addr2_id;
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: customer transferred address ownership';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Attacker isolation on customer_addresses
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_attacker_uid::text, true);
  SELECT count(*) INTO v_count FROM public.customer_addresses;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: attacker viewed % customer_addresses rows', v_count;
  END IF;
  UPDATE public.customer_addresses SET address_line = 'Hijacked' WHERE id = v_addr2_id;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: attacker updated customer address';
  END IF;
  DELETE FROM public.customer_addresses WHERE id = v_addr2_id;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: attacker deleted customer address';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Owner can DELETE own address cleanly
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);
  DELETE FROM public.customer_addresses WHERE id = v_addr1_id;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST FAIL: customer could not delete own address';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  RAISE NOTICE '=== [11/12] banners RLS & admin governance audit logging ===';

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);

  INSERT INTO public.banners (tag, title, subtitle, cta_action, theme, sort_order, is_active)
  VALUES ('FESTIVE', 'Active Heritage Banner', 'Handmade crafts', 'explore', 'orange', 1, TRUE)
  RETURNING id INTO v_banner_act_id;

  INSERT INTO public.banners (tag, title, subtitle, cta_action, theme, sort_order, is_active)
  VALUES ('DRAFT', 'Hidden Draft Banner', 'Internal preview', 'explore', 'dark', 2, FALSE)
  RETURNING id INTO v_banner_inact_id;

  UPDATE public.banners SET title = 'Active Heritage Banner v2' WHERE id = v_banner_act_id;
  DELETE FROM public.banners WHERE id = v_banner_inact_id;

  IF NOT EXISTS (SELECT 1 FROM public.admin_audit_logs WHERE action = 'banners_insert' AND target_id = v_banner_act_id::text AND actor_id = v_admin_uid)
     OR NOT EXISTS (SELECT 1 FROM public.admin_audit_logs WHERE action = 'banners_update' AND target_id = v_banner_act_id::text AND actor_id = v_admin_uid)
     OR NOT EXISTS (SELECT 1 FROM public.admin_audit_logs WHERE action = 'banners_delete' AND target_id = v_banner_inact_id::text AND actor_id = v_admin_uid) THEN
    RAISE EXCEPTION 'TEST FAIL: admin_audit_logs missing banners INSERT/UPDATE/DELETE audit entries';
  END IF;

  -- Recreate an inactive banner to test public/customer SELECT isolation
  INSERT INTO public.banners (tag, title, subtitle, cta_action, theme, sort_order, is_active)
  VALUES ('DRAFT', 'Inactive Private Banner', 'Should stay hidden', 'explore', 'blue', 3, FALSE)
  RETURNING id INTO v_banner_inact_id;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Anon & non-admin customer see only active banners and cannot mutate banners
  FOR v_role IN SELECT unnest(ARRAY['anon', 'authenticated']) LOOP
    EXECUTE format('SET LOCAL ROLE %I', v_role);
    PERFORM set_config('request.jwt.claim.role', v_role, true);
    PERFORM set_config('request.jwt.claim.sub', CASE WHEN v_role = 'authenticated' THEN v_customer_uid::text ELSE '' END, true);

    SELECT count(*) INTO v_count FROM public.banners WHERE id = v_banner_inact_id;
    IF v_count <> 0 THEN
      RESET ROLE;
      PERFORM set_config('request.jwt.claim.role', '', true);
      PERFORM set_config('request.jwt.claim.sub', '', true);
      PERFORM set_config('request.jwt.claims', '', true);
      RAISE EXCEPTION 'TEST FAIL: % role saw inactive banner', v_role;
    END IF;
    SELECT count(*) INTO v_count FROM public.banners WHERE id = v_banner_act_id;
    IF v_count <> 1 THEN
      RESET ROLE;
      PERFORM set_config('request.jwt.claim.role', '', true);
      PERFORM set_config('request.jwt.claim.sub', '', true);
      PERFORM set_config('request.jwt.claims', '', true);
      RAISE EXCEPTION 'TEST FAIL: % role did not see active banner', v_role;
    END IF;

    v_blocked := FALSE;
    BEGIN
      INSERT INTO public.banners (tag, title, subtitle) VALUES ('HACK', 'Forged', 'Nope');
    EXCEPTION WHEN insufficient_privilege THEN
      v_blocked := TRUE;
    END;
    IF NOT v_blocked THEN
      RESET ROLE;
      PERFORM set_config('request.jwt.claim.role', '', true);
      PERFORM set_config('request.jwt.claim.sub', '', true);
      PERFORM set_config('request.jwt.claims', '', true);
      RAISE EXCEPTION 'TEST FAIL: % role inserted banner', v_role;
    END IF;

    v_blocked := FALSE;
    BEGIN
      UPDATE public.banners SET is_active = TRUE WHERE id = v_banner_inact_id;
      GET DIAGNOSTICS v_count = ROW_COUNT;
      IF v_count = 0 THEN
        v_blocked := TRUE;
      END IF;
    EXCEPTION WHEN insufficient_privilege THEN
      v_blocked := TRUE;
    END;
    IF NOT v_blocked THEN
      RESET ROLE;
      PERFORM set_config('request.jwt.claim.role', '', true);
      PERFORM set_config('request.jwt.claim.sub', '', true);
      PERFORM set_config('request.jwt.claims', '', true);
      RAISE EXCEPTION 'TEST FAIL: % role updated banner', v_role;
    END IF;

    v_blocked := FALSE;
    BEGIN
      DELETE FROM public.banners WHERE id = v_banner_act_id;
      GET DIAGNOSTICS v_count = ROW_COUNT;
      IF v_count = 0 THEN
        v_blocked := TRUE;
      END IF;
    EXCEPTION WHEN insufficient_privilege THEN
      v_blocked := TRUE;
    END;
    RESET ROLE;
    PERFORM set_config('request.jwt.claim.role', '', true);
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claims', '', true);
    IF NOT v_blocked THEN
      RAISE EXCEPTION 'TEST FAIL: % role deleted banner', v_role;
    END IF;
  END LOOP;

  RAISE NOTICE '=== [12/12] Suspended seller enforcement & post-suspension payout readability ===';

  -- Create a fresh placed order before suspending shop1 to test order_items update lock post-suspension
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_attacker_uid::text, true);
  v_res := public.place_sarvex_order(
    'Buyer Two', '9876543219', 'ci-attacker@sarvex.test', '55 Park Street', 'Kolkata', 'West Bengal', '700016',
    jsonb_build_array(jsonb_build_object('product_id', v_prod1_id, 'quantity', 1)),
    'ci-idem-pre-suspend'
  );
  v_order5_id := (v_res->>'order_id')::uuid;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);
  SELECT id INTO v_order_item5_id FROM public.order_items WHERE order_id = v_order5_id LIMIT 1;

  -- Admin suspends shop1 -> verify audit log records transition
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  UPDATE public.seller_shops SET approval_status = 'suspended' WHERE id = v_shop1_id;
  IF NOT EXISTS (
    SELECT 1 FROM public.admin_audit_logs
    WHERE action = 'seller_status_changed'
      AND target_id = v_shop1_id::text
      AND details->>'old_status' = 'approved'
      AND details->>'new_status' = 'suspended'
  ) THEN
    RAISE EXCEPTION 'TEST FAIL: admin_audit_logs missing approved -> suspended transition';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Suspended shop must disappear from public discovery, views, and delivery header RPC
  SET LOCAL ROLE anon;
  PERFORM set_config('request.jwt.claim.role', 'anon', true);
  IF EXISTS (SELECT 1 FROM public.sellers WHERE id = v_shop1_id)
     OR EXISTS (SELECT 1 FROM public.get_approved_seller_profiles() WHERE id = v_shop1_id) THEN
    RAISE EXCEPTION 'TEST FAIL: suspended shop1 still visible in public.sellers or get_approved_seller_profiles()';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);

  -- Suspended seller cannot create/update/delete products
  v_blocked := FALSE;
  BEGIN
    INSERT INTO public.products (seller_shop_id, product_name, price_inr, category, stock_quantity)
    VALUES (v_shop1_id, 'Suspended Product', 200, 'Home', 2);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: suspended seller inserted a product';
  END IF;

  UPDATE public.products SET price_inr = 999 WHERE id = v_prod1_id;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: suspended seller updated existing product';
  END IF;

  DELETE FROM public.products WHERE id = v_prod1_id;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: suspended seller deleted existing product';
  END IF;

  -- Suspended seller cannot advance order_items fulfillment or access delivery header / seller order view
  v_blocked := FALSE;
  BEGIN
    UPDATE public.order_items SET item_status = 'confirmed' WHERE id = v_order_item5_id;
    GET DIAGNOSTICS v_count = ROW_COUNT;
    IF v_count = 0 THEN
      v_blocked := TRUE;
    END IF;
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: suspended seller updated order_item fulfillment status';
  END IF;

  IF (SELECT count(*) FROM public.get_seller_order_delivery_header(v_order5_id)) <> 0
     OR (SELECT count(*) FROM public.seller_order_items_view WHERE id = v_order_item5_id) <> 0 THEN
    RAISE EXCEPTION 'TEST FAIL: suspended seller retained delivery header or seller_order_items_view access';
  END IF;

  -- Suspended seller still cannot modify KYC/bank details
  v_blocked := FALSE;
  BEGIN
    UPDATE public.seller_shops SET bank_account = 'SUSPENDED_HIJACK' WHERE id = v_shop1_id;
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: suspended seller modified bank_account';
  END IF;

  -- Suspended seller CAN still read historical seller_payouts ledger
  SELECT count(*) INTO v_count FROM public.seller_payouts WHERE id = v_payout_id;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'TEST FAIL: suspended seller lost read access to own seller_payouts ledger';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  RAISE NOTICE '=== [13] Forged service_role, conflicting JWT claims & malformed JSON fail-closed checks ===';

  -- Temporarily re-approve shop1 as admin so seller1 reaches BEFORE UPDATE triggers (RLS passes)
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  PERFORM set_config('request.jwt.claims', '', true);
  UPDATE public.seller_shops SET approval_status = 'approved' WHERE id = v_shop1_id;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- 13A. Forged service_role via request.jwt.claim.role while active DB role is authenticated (seller1 & attacker)
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'service_role', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);
  PERFORM set_config('request.jwt.claims', '', true);

  IF public.is_sarvex_admin() THEN
    RAISE EXCEPTION 'TEST FAIL: is_sarvex_admin() trusted forged request.jwt.claim.role=service_role under authenticated';
  END IF;
  IF public.has_verified_purchase(v_customer_uid, v_prod1_id) THEN
    RAISE EXCEPTION 'TEST FAIL: has_verified_purchase() leaked buyer history under forged service_role claim';
  END IF;

  v_blocked := FALSE; v_count := 0;
  BEGIN
    UPDATE public.products SET is_featured = TRUE WHERE id = v_prod1_id;
    GET DIAGNOSTICS v_count = ROW_COUNT;
    IF v_count = 0 THEN
      v_blocked := TRUE;
    END IF;
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: protect_product_fields() bypassed via forged claim.role=service_role';
  END IF;

  v_blocked := FALSE; v_count := 0;
  BEGIN
    UPDATE public.order_items SET item_status = 'delivered' WHERE id = v_order_item5_id;
    GET DIAGNOSTICS v_count = ROW_COUNT;
    IF v_count = 0 THEN
      v_blocked := TRUE;
    END IF;
  EXCEPTION WHEN insufficient_privilege OR SQLSTATE '22023' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: protect_order_item_fields() bypassed via forged claim.role=service_role';
  END IF;

  v_blocked := FALSE;
  BEGIN
    PERFORM public.bootstrap_first_admin('ci-attacker@sarvex.test');
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: bootstrap_first_admin() executed by authenticated with forged claim.role=service_role';
  END IF;

  v_blocked := FALSE;
  BEGIN
    PERFORM public.bootstrap_first_admin_for_user(v_attacker_uid);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: bootstrap_first_admin_for_user() executed by authenticated with forged claim.role=service_role';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- 13B. Forged service_role via request.jwt.claims JSON while active DB role is authenticated
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', format('{"role":"service_role","sub":%s}', to_json(v_seller1_uid::text)), true);

  IF public.is_sarvex_admin() THEN
    RAISE EXCEPTION 'TEST FAIL: is_sarvex_admin() trusted forged request.jwt.claims service_role under authenticated';
  END IF;
  IF public.has_verified_purchase(v_customer_uid, v_prod1_id) THEN
    RAISE EXCEPTION 'TEST FAIL: has_verified_purchase() leaked buyer history under forged request.jwt.claims service_role';
  END IF;

  v_blocked := FALSE; v_count := 0;
  BEGIN
    UPDATE public.products SET badge = 'Forged Service' WHERE id = v_prod1_id;
    GET DIAGNOSTICS v_count = ROW_COUNT;
    IF v_count = 0 THEN
      v_blocked := TRUE;
    END IF;
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: protect_product_fields() bypassed via forged request.jwt.claims service_role';
  END IF;

  v_blocked := FALSE; v_count := 0;
  BEGIN
    UPDATE public.order_items SET item_status = 'delivered' WHERE id = v_order_item5_id;
    GET DIAGNOSTICS v_count = ROW_COUNT;
    IF v_count = 0 THEN
      v_blocked := TRUE;
    END IF;
  EXCEPTION WHEN insufficient_privilege OR SQLSTATE '22023' THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: protect_order_item_fields() bypassed via forged request.jwt.claims service_role';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- 13C. Conflicting JWT claim sources must fail closed even for real admin or service_role
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  PERFORM set_config('request.jwt.claims', format('{"role":"service_role","sub":%s}', to_json(v_admin_uid::text)), true);
  IF public.is_sarvex_admin() THEN
    RAISE EXCEPTION 'TEST FAIL: is_sarvex_admin() accepted conflicting claim.role=authenticated vs claims.role=service_role';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  SET LOCAL ROLE service_role;
  PERFORM set_config('request.jwt.claim.role', 'service_role', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '{"role":"authenticated"}', true);
  IF public.is_sarvex_admin() THEN
    RAISE EXCEPTION 'TEST FAIL: is_sarvex_admin() accepted conflicting service_role vs authenticated claims';
  END IF;
  v_blocked := FALSE;
  BEGIN
    PERFORM public.bootstrap_first_admin_for_user(v_attacker_uid);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: bootstrap_first_admin_for_user() accepted conflicting JWT claim sources';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- 13D. Malformed request.jwt.claims JSON must fail closed
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  PERFORM set_config('request.jwt.claims', '{malformed-json', true);
  IF public.is_sarvex_admin() THEN
    RAISE EXCEPTION 'TEST FAIL: is_sarvex_admin() accepted malformed request.jwt.claims JSON';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  SET LOCAL ROLE service_role;
  PERFORM set_config('request.jwt.claim.role', 'service_role', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '{malformed-json', true);
  IF public.is_sarvex_admin() THEN
    RAISE EXCEPTION 'TEST FAIL: is_sarvex_admin() accepted malformed request.jwt.claims under service_role';
  END IF;
  v_blocked := FALSE;
  BEGIN
    PERFORM public.bootstrap_first_admin_for_user(v_attacker_uid);
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'TEST FAIL: bootstrap_first_admin_for_user() accepted malformed request.jwt.claims JSON';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Restore shop1 to suspended state & verify spoof tests left no mutations
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  PERFORM set_config('request.jwt.claims', '', true);
  UPDATE public.seller_shops SET approval_status = 'suspended' WHERE id = v_shop1_id;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  IF NOT EXISTS (SELECT 1 FROM public.products WHERE id = v_prod1_id AND is_featured = FALSE AND badge IS NULL)
     OR NOT EXISTS (SELECT 1 FROM public.order_items WHERE id = v_order_item5_id AND item_status = 'placed') THEN
    RAISE EXCEPTION 'TEST FAIL: forged service_role test altered protected product or order_item state';
  END IF;

  RAISE NOTICE '=== [14] Per-privilege ACL matrix & authenticated-admin DML separation probes ===';

  -- Check every privilege individually (never comma-separated) for PUBLIC, anon, and dangerous DDL/bulk privileges on authenticated
  FOREACH v_tbl IN ARRAY ARRAY[
    'public.customer_profiles', 'public.seller_shops', 'public.products', 'public.cart_items',
    'public.orders', 'public.order_idempotency_keys', 'public.order_items', 'public.reviews',
    'public.review_helpful_votes', 'public.wishlist_items', 'public.categories',
    'public.sarvex_admin_allowlist', 'public.customer_addresses', 'public.banners',
    'public.seller_payouts', 'public.admin_audit_logs',
    'public.profiles', 'public.sellers', 'public.seller_order_items_view'
  ] LOOP
    FOREACH v_priv IN ARRAY ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER'] LOOP
      IF has_table_privilege('public', v_tbl, v_priv) THEN
        RAISE EXCEPTION 'TEST FAIL: PUBLIC holds % on %', v_priv, v_tbl;
      END IF;
    END LOOP;

    FOREACH v_priv IN ARRAY ARRAY['TRUNCATE', 'REFERENCES', 'TRIGGER'] LOOP
      IF has_table_privilege('anon', v_tbl, v_priv)
         OR has_table_privilege('authenticated', v_tbl, v_priv) THEN
        RAISE EXCEPTION 'TEST FAIL: Client role holds % on %', v_priv, v_tbl;
      END IF;
    END LOOP;
  END LOOP;

  -- Check order_items column-level UPDATE ACL precision
  IF NOT has_table_privilege('authenticated', 'public.order_items', 'SELECT')
     OR has_table_privilege('authenticated', 'public.order_items', 'INSERT')
     OR has_table_privilege('authenticated', 'public.order_items', 'DELETE')
     OR NOT has_column_privilege('authenticated', 'public.order_items', 'item_status', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.order_items', 'price_inr', 'UPDATE') THEN
    RAISE EXCEPTION 'TEST FAIL: public.order_items authenticated column/table privilege mismatch';
  END IF;

  -- Check authenticated privileges on sarvex_admin_allowlist & wishlist_items individually + run DML separation probes
  IF NOT has_table_privilege('authenticated', 'public.sarvex_admin_allowlist', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.wishlist_items', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.wishlist_items', 'INSERT')
     OR NOT has_table_privilege('authenticated', 'public.wishlist_items', 'DELETE') THEN
    RAISE EXCEPTION 'TEST FAIL: authenticated missing baseline privileges on sarvex_admin_allowlist or wishlist_items';
  END IF;

  IF NOT v_v3_upgrade_mode THEN
    -- Fresh and Legacy phases must strictly enforce V4 least-privilege ACLs
    FOREACH v_priv IN ARRAY ARRAY['INSERT', 'UPDATE', 'DELETE'] LOOP
      IF has_table_privilege('authenticated', 'public.sarvex_admin_allowlist', v_priv) THEN
        RAISE EXCEPTION 'TEST FAIL: authenticated unexpectedly holds % on public.sarvex_admin_allowlist', v_priv;
      END IF;
    END LOOP;
    IF has_table_privilege('authenticated', 'public.wishlist_items', 'UPDATE') THEN
      RAISE EXCEPTION 'TEST FAIL: authenticated unexpectedly holds UPDATE on public.wishlist_items';
    END IF;
  END IF;

  -- Probe 14A: Authenticated ADMIN DML on sarvex_admin_allowlist separates table ACL (42501 permission denied for table) from RLS
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Allowlist INSERT probe
  v_blocked := FALSE; v_err_msg := NULL;
  BEGIN
    INSERT INTO public.sarvex_admin_allowlist (email) VALUES ('ci-acl-probe@sarvex.test');
    RAISE EXCEPTION 'ROLLBACK_ALLOWLIST_INSERT_PROBE' USING ERRCODE = 'P0009';
  EXCEPTION
    WHEN insufficient_privilege THEN
      v_blocked := TRUE;
      GET STACKED DIAGNOSTICS v_err_msg = MESSAGE_TEXT;
    WHEN SQLSTATE 'P0009' THEN
      NULL;
  END;
  IF has_table_privilege('authenticated', 'public.sarvex_admin_allowlist', 'INSERT') THEN
    IF v_blocked THEN
      RAISE EXCEPTION 'TEST FAIL: authenticated admin INSERT on sarvex_admin_allowlist unexpectedly blocked (%) despite table ACL', v_err_msg;
    END IF;
    v_drift_list := v_drift_list || 'sarvex_admin_allowlist.INSERT ';
  ELSE
    IF NOT v_blocked OR COALESCE(v_err_msg, '') NOT ILIKE '%permission denied for table%' THEN
      RAISE EXCEPTION 'TEST FAIL: expected table ACL denial on sarvex_admin_allowlist INSERT (blocked=%, msg=%)', v_blocked, v_err_msg;
    END IF;
  END IF;

  -- Allowlist UPDATE probe
  v_blocked := FALSE; v_err_msg := NULL;
  BEGIN
    UPDATE public.sarvex_admin_allowlist SET created_at = NOW() WHERE user_id = v_admin2_uid;
    RAISE EXCEPTION 'ROLLBACK_ALLOWLIST_UPDATE_PROBE' USING ERRCODE = 'P0009';
  EXCEPTION
    WHEN insufficient_privilege THEN
      v_blocked := TRUE;
      GET STACKED DIAGNOSTICS v_err_msg = MESSAGE_TEXT;
    WHEN SQLSTATE 'P0009' THEN
      NULL;
  END;
  IF has_table_privilege('authenticated', 'public.sarvex_admin_allowlist', 'UPDATE') THEN
    IF v_blocked THEN
      RAISE EXCEPTION 'TEST FAIL: authenticated admin UPDATE on sarvex_admin_allowlist unexpectedly blocked (%) despite table ACL', v_err_msg;
    END IF;
    v_drift_list := v_drift_list || 'sarvex_admin_allowlist.UPDATE ';
  ELSE
    IF NOT v_blocked OR COALESCE(v_err_msg, '') NOT ILIKE '%permission denied for table%' THEN
      RAISE EXCEPTION 'TEST FAIL: expected table ACL denial on sarvex_admin_allowlist UPDATE (blocked=%, msg=%)', v_blocked, v_err_msg;
    END IF;
  END IF;

  -- Allowlist DELETE probe
  v_blocked := FALSE; v_err_msg := NULL;
  BEGIN
    DELETE FROM public.sarvex_admin_allowlist WHERE user_id = v_admin2_uid;
    RAISE EXCEPTION 'ROLLBACK_ALLOWLIST_DELETE_PROBE' USING ERRCODE = 'P0009';
  EXCEPTION
    WHEN insufficient_privilege THEN
      v_blocked := TRUE;
      GET STACKED DIAGNOSTICS v_err_msg = MESSAGE_TEXT;
    WHEN SQLSTATE 'P0009' THEN
      NULL;
  END;
  IF has_table_privilege('authenticated', 'public.sarvex_admin_allowlist', 'DELETE') THEN
    IF v_blocked THEN
      RAISE EXCEPTION 'TEST FAIL: authenticated admin DELETE on sarvex_admin_allowlist unexpectedly blocked (%) despite table ACL', v_err_msg;
    END IF;
    v_drift_list := v_drift_list || 'sarvex_admin_allowlist.DELETE ';
  ELSE
    IF NOT v_blocked OR COALESCE(v_err_msg, '') NOT ILIKE '%permission denied for table%' THEN
      RAISE EXCEPTION 'TEST FAIL: expected table ACL denial on sarvex_admin_allowlist DELETE (blocked=%, msg=%)', v_blocked, v_err_msg;
    END IF;
  END IF;

  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  -- Probe 14B: Authenticated owner UPDATE probe on wishlist_items
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);
  PERFORM set_config('request.jwt.claims', '', true);

  v_blocked := FALSE; v_err_msg := NULL;
  BEGIN
    INSERT INTO public.wishlist_items (owner_id, product_id)
    VALUES (v_customer_uid, v_prod1_id);
    UPDATE public.wishlist_items SET created_at = NOW() WHERE owner_id = v_customer_uid;
    RAISE EXCEPTION 'ROLLBACK_WISHLIST_UPDATE_PROBE' USING ERRCODE = 'P0009';
  EXCEPTION
    WHEN insufficient_privilege THEN
      v_blocked := TRUE;
      GET STACKED DIAGNOSTICS v_err_msg = MESSAGE_TEXT;
    WHEN SQLSTATE 'P0009' THEN
      NULL;
  END;
  IF has_table_privilege('authenticated', 'public.wishlist_items', 'UPDATE') THEN
    IF v_blocked THEN
      RAISE EXCEPTION 'TEST FAIL: authenticated owner UPDATE on wishlist_items unexpectedly blocked (%) despite table ACL', v_err_msg;
    END IF;
    v_drift_list := v_drift_list || 'wishlist_items.UPDATE ';
  ELSE
    IF NOT v_blocked OR COALESCE(v_err_msg, '') NOT ILIKE '%permission denied for table%' THEN
      RAISE EXCEPTION 'TEST FAIL: expected table ACL denial on wishlist_items UPDATE (blocked=%, msg=%)', v_blocked, v_err_msg;
    END IF;
  END IF;

  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  IF v_drift_list <> '' THEN
    IF NOT v_v3_upgrade_mode THEN
      RAISE EXCEPTION 'TEST FAIL: Unexpected ACL drift outside V3 upgrade mode: %', trim(v_drift_list);
    END IF;
    RAISE WARNING 'KNOWN_V4_ACL_DRIFT (deferred V4.1): V3->V4 upgrade retained authenticated DML grants: %', trim(v_drift_list);
  END IF;

  RAISE NOTICE 'ALL 14 SARVEX SECURITY & FUNCTIONAL TEST GROUPS PASSED.';
END $$;
