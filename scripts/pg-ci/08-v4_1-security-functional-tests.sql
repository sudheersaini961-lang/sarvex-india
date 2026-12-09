-- ============================================================================
-- SARVEX V4.1 CI SECURITY & FUNCTIONAL TEST SUITE
-- Runs on isolated PostgreSQL 15 / 16 / 17 CI databases upgraded to V4.1.
-- Verifies:
--   1. Fail-closed global write freeze (marketplace_writes_enabled = FALSE)
--      & scoped maintenance_context (including multi-row target_id IS NULL)
--   2. service_role exclusion on marketplace writes/RPCs vs bootstrap allowlist
--   3. Option A immutable orders.total_amount + per-item customer/seller cancel
--   4. Multi-seller partial cancellation, stock restore & COD active_total_amount
--   5. Strict seller fulfillment (placed->confirmed->packed->shipped, NO confirmed->shipped)
--   6. Idempotent active no-op & batch rejection on terminal states (22023)
--   7. Soft archive filtering & hard DELETE protection on referenced records (23503)
--   8. Quarantined legacy order lockout & DBA reconcile_quarantined_order
--   9. Resets marketplace_writes_enabled = FALSE before exiting
-- ============================================================================

DO $v4_1_sec_func$
DECLARE
  v_admin_uid        UUID := 'b4100000-0000-4000-8000-000000000001';
  v_seller1_uid      UUID := 'b4100000-0000-4000-8000-000000000002';
  v_seller2_uid      UUID := 'b4100000-0000-4000-8000-000000000003';
  v_customer_uid     UUID := 'b4100000-0000-4000-8000-000000000004';
  v_attacker_uid     UUID := 'b4100000-0000-4000-8000-000000000005';
  v_claim_uid           UUID := 'b4100000-0000-4000-8000-000000000006';
  v_deleted_uid         UUID := 'b4100000-0000-4000-8000-000000000007';
  v_unconfirmed_uid     UUID := 'b4100000-0000-4000-8000-000000000008';
  v_claim_seat_id       UUID := 'b4100000-0000-4000-8000-000000000806';
  v_deleted_seat_id     UUID := 'b4100000-0000-4000-8000-000000000807';
  v_unconfirmed_seat_id UUID := 'b4100000-0000-4000-8000-000000000808';

  v_shop1_id         UUID := 'b4100000-0000-4000-8000-000000000101';
  v_shop2_id         UUID := 'b4100000-0000-4000-8000-000000000102';
  v_prod1_id         UUID := 'b4100000-0000-4000-8000-000000000201';
  v_prod2_id         UUID := 'b4100000-0000-4000-8000-000000000202';
  v_prod_unused_id   UUID := 'b4100000-0000-4000-8000-000000000203';

  v_order1_id        UUID;
  v_item1a_id        UUID;
  v_item1b_id        UUID;
  v_order2_id        UUID;
  v_item2a_id        UUID;
  v_item2b_id        UUID;
  v_item2c_id        UUID;
  v_q_order_id       UUID := 'b4100000-0000-4000-8000-000000000901';
  v_q_item_id        UUID := 'b4100000-0000-4000-8000-000000000902';

  v_res              JSONB;
  v_runtime          JSONB;
  v_blocked          BOOLEAN;
  v_sqlstate         TEXT;
  v_err_msg          TEXT;
  v_cnt              BIGINT;
  v_stock            INTEGER;
  v_total            NUMERIC(12,2);
  v_active           NUMERIC(12,2);
  v_cancelled        NUMERIC(12,2);
  v_status           TEXT;
  v_recon            TEXT;
  v_admin_archived   BOOLEAN;
  v_existing_admins  INTEGER;
  v_claimed_role     TEXT;
  v_seat_bound_uid   UUID;
BEGIN
  -- Clear any lingering JWT GUCs
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  RAISE NOTICE '=== [1/9] Fail-Closed Default Write Freeze & Maintenance Context ===';
  v_runtime := public.get_marketplace_runtime_status();
  IF COALESCE((v_runtime ->> 'marketplace_writes_enabled')::boolean, TRUE) IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: marketplace_writes_enabled expected FALSE on startup, got %', v_runtime;
  END IF;

  -- Unscoped DBA_DIRECT insert into categories must fail under trg_00_enforce_marketplace_write_freeze
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    INSERT INTO public.categories (id, name, slug, icon)
    VALUES ('v41-unscoped-fail', 'Unscoped Fail', 'v41-unscoped-fail', 'Lock');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE, v_err_msg = MESSAGE_TEXT;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Unscoped DBA_DIRECT write succeeded during write freeze (state=%, msg=%)', v_sqlstate, v_err_msg;
  END IF;

  -- Seed auth users (stub auth schema) using scoped maintenance_context for on_auth_user_created_sarvex -> customer_profiles trigger
  INSERT INTO sarvex_internal.maintenance_context (txid, backend_pid, operation, target_table, target_id)
  VALUES (txid_current(), pg_backend_pid(), 'v4_1_migration_backfill', 'customer_profiles', NULL);

  INSERT INTO auth.users (id, email, email_confirmed_at, raw_user_meta_data)
  VALUES
    (v_admin_uid,    'v41-admin@example.test',    NOW(), '{"full_name":"V41 Admin"}'::jsonb),
    (v_seller1_uid,  'v41-seller1@example.test',  NOW(), '{"full_name":"V41 Seller One"}'::jsonb),
    (v_seller2_uid,  'v41-seller2@example.test',  NOW(), '{"full_name":"V41 Seller Two"}'::jsonb),
    (v_customer_uid, 'v41-customer@example.test', NOW(), '{"full_name":"V41 Customer"}'::jsonb),
    (v_attacker_uid, 'v41-attacker@example.test', NOW(), '{"full_name":"V41 Attacker"}'::jsonb)
  ON CONFLICT (id) DO NOTHING;

  DELETE FROM sarvex_internal.maintenance_context
  WHERE txid = txid_current()
    AND backend_pid = pg_backend_pid()
    AND operation = 'v4_1_migration_backfill'
    AND target_table = 'customer_profiles';

  -- Verify authenticated caller cannot write cart/orders or RPCs while writes are frozen
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.place_sarvex_order(
      'Frozen Customer', '9876543210', 'v41-customer@example.test',
      '12 MG Road', 'Bengaluru', 'Karnataka', '560001',
      jsonb_build_array(jsonb_build_object('product_id', v_prod1_id, 'quantity', 1)),
      'v41-frozen-order'
    );
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: place_sarvex_order did not fail closed during write freeze (state=%)', v_sqlstate;
  END IF;

  -- V4.1.3: vote_review_helpful & claim_sarvex_admin_seat must also fail closed (42501) during write freeze
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.vote_review_helpful(gen_random_uuid());
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: vote_review_helpful did not fail closed during write freeze (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.claim_sarvex_admin_seat();
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: claim_sarvex_admin_seat did not fail closed during write freeze (state=%)', v_sqlstate;
  END IF;

  -- Negative check: Conflicting JWT role claims & missing auth.uid() under authenticated role -> INVALID_CONTEXT (42501)
  PERFORM set_config('request.jwt.claims', '{"role":"service_role"}', true);
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.update_sarvex_order_items_status(ARRAY[gen_random_uuid()], 'confirmed');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.1 TEST FAIL: Conflicting JWT role GUCs were not rejected with 42501 (state=%)', v_sqlstate;
  END IF;

  PERFORM set_config('request.jwt.claims', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.cancel_sarvex_order(gen_random_uuid());
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.1 TEST FAIL: Authenticated role without auth.uid() was not rejected with 42501 (state=%)', v_sqlstate;
  END IF;

  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claims', '', true);

  RAISE NOTICE '=== [2/9] service_role Bootstrap Boundary vs Admin Exclusion ===';
  SELECT count(*) INTO v_existing_admins FROM public.sarvex_admin_allowlist;
  IF v_existing_admins = 0 THEN
    -- Test bootstrap_first_admin_for_user works cleanly under service_role when writes_enabled = FALSE
    SET LOCAL ROLE service_role;
    PERFORM set_config('request.jwt.claim.role', 'service_role', true);
    v_res := public.bootstrap_first_admin_for_user(v_admin_uid);
    RESET ROLE;
    PERFORM set_config('request.jwt.claim.role', '', true);
    IF COALESCE((v_res ->> 'success')::boolean, FALSE) IS DISTINCT FROM TRUE THEN
      RAISE EXCEPTION 'V4.1 TEST FAIL: bootstrap_first_admin_for_user failed for service_role: %', v_res;
    END IF;
  ELSE
    -- Existing V3/legacy DB already has an admin seat; register v_admin_uid via DBA maintenance_context
    INSERT INTO sarvex_internal.maintenance_context (txid, backend_pid, operation, target_table, target_id)
    VALUES
      (txid_current(), pg_backend_pid(), 'bootstrap_first_admin', 'sarvex_admin_allowlist', NULL),
      (txid_current(), pg_backend_pid(), 'bootstrap_first_admin', 'customer_profiles', NULL);
    INSERT INTO public.sarvex_admin_allowlist (id, user_id, email)
    VALUES (gen_random_uuid(), v_admin_uid, 'v41-admin@example.test')
    ON CONFLICT DO NOTHING;
    INSERT INTO public.customer_profiles (owner_id, email, display_name, account_role)
    VALUES (v_admin_uid, 'v41-admin@example.test', 'V41 Admin', 'admin')
    ON CONFLICT (owner_id) DO UPDATE SET account_role = 'admin';
    DELETE FROM sarvex_internal.maintenance_context
    WHERE txid = txid_current() AND backend_pid = pg_backend_pid() AND operation = 'bootstrap_first_admin';
  END IF;

  -- Seed seller profiles, shops, categories, products using multi-row maintenance_context (target_id IS NULL)
  INSERT INTO sarvex_internal.maintenance_context (txid, backend_pid, operation, target_table, target_id)
  VALUES (txid_current(), pg_backend_pid(), 'v4_1_migration_backfill', NULL, NULL);

  INSERT INTO public.customer_profiles (owner_id, email, display_name, account_role)
  VALUES
    (v_seller1_uid,  'v41-seller1@example.test',  'Seller One',  'seller'),
    (v_seller2_uid,  'v41-seller2@example.test',  'Seller Two',  'seller'),
    (v_customer_uid, 'v41-customer@example.test', 'Customer',    'customer'),
    (v_attacker_uid, 'v41-attacker@example.test', 'Attacker',    'customer')
  ON CONFLICT (owner_id) DO UPDATE SET account_role = EXCLUDED.account_role;

  INSERT INTO public.categories (id, name, slug, icon)
  VALUES ('v41-electronics', 'V41 Electronics', 'v41-electronics', 'Cpu')
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.seller_shops (id, owner_id, shop_name, owner_name, phone, city, state, pincode, approval_status, commission_rate, is_archived)
  VALUES
    (v_shop1_id, v_seller1_uid, 'V41 Shop One', 'Seller One', '9876543211', 'Pune', 'Maharashtra', '411001', 'approved', 10.0, FALSE),
    (v_shop2_id, v_seller2_uid, 'V41 Shop Two', 'Seller Two', '9876543212', 'Jaipur', 'Rajasthan', '302001', 'approved', 12.0, FALSE)
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.products (id, seller_shop_id, category, product_name, price_inr, mrp, stock_quantity, is_archived)
  VALUES
    (v_prod1_id, v_shop1_id, 'v41-electronics', 'V41 Router', 450.50, 600.00, 20, FALSE),
    (v_prod2_id, v_shop2_id, 'v41-electronics', 'V41 Switch', 1200.00, 1500.00, 15, FALSE),
    (v_prod_unused_id, v_shop1_id, 'v41-electronics', 'V41 Unreferenced Cable', 199.00, 299.00, 5, FALSE)
  ON CONFLICT (id) DO NOTHING;

  DELETE FROM sarvex_internal.maintenance_context
  WHERE txid = txid_current() AND backend_pid = pg_backend_pid() AND operation = 'v4_1_migration_backfill';

  -- Temporarily enable writes ONLY for isolated functional suite (always reverted to FALSE in step [9/9])
  UPDATE sarvex_internal.marketplace_runtime_controls
  SET marketplace_writes_enabled = TRUE, updated_reason = 'CI V4.1 isolated test execution'
  WHERE id = 1;

  RAISE NOTICE '=== [3/9] service_role Marketplace Exclusion ===';
  SET LOCAL ROLE service_role;
  PERFORM set_config('request.jwt.claim.role', 'service_role', true);

  IF public.is_sarvex_admin() IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: public.is_sarvex_admin() returned TRUE for service_role!';
  END IF;

  IF public.has_verified_purchase(v_customer_uid, v_prod1_id) IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: public.has_verified_purchase() returned TRUE for service_role!';
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.cancel_sarvex_order_item(gen_random_uuid());
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: service_role was not blocked from cancel_sarvex_order_item (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    UPDATE public.products SET stock_quantity = 999 WHERE id = v_prod1_id;
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: service_role mutated public.products (state=%)', v_sqlstate;
  END IF;

  -- Expanded service_role denial across ALL transactional RPCs & direct protected tables
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.place_sarvex_order(
      'SR Bypass', '9876543210', 'sr@example.test', '1 Road', 'Pune', 'Maharashtra', '411001',
      jsonb_build_array(jsonb_build_object('product_id', v_prod1_id, 'quantity', 1))
    );
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.1 TEST FAIL: service_role allowed 8-arg place_sarvex_order (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.place_sarvex_order(
      'SR Bypass', '9876543210', 'sr@example.test', '1 Road', 'Pune', 'Maharashtra', '411001',
      jsonb_build_array(jsonb_build_object('product_id', v_prod1_id, 'quantity', 1)), 'sr-key'
    );
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.1 TEST FAIL: service_role allowed 9-arg place_sarvex_order (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.cancel_sarvex_order(gen_random_uuid());
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.1 TEST FAIL: service_role allowed cancel_sarvex_order (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.update_sarvex_order_items_status(ARRAY[gen_random_uuid()], 'confirmed');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.1 TEST FAIL: service_role allowed update_sarvex_order_items_status (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM sarvex_internal.reconcile_quarantined_order(gen_random_uuid(), 'service_role attempt');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.1 TEST FAIL: service_role accessed reconcile_quarantined_order (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.vote_review_helpful(gen_random_uuid());
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: service_role accessed vote_review_helpful (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.claim_sarvex_admin_seat();
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: service_role accessed claim_sarvex_admin_seat (state=%)', v_sqlstate;
  END IF;

  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);

  -- Negative check: authenticated non-admin role escalation & direct protected table / admin-only operation denial
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_attacker_uid::text, true);

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    UPDATE public.customer_profiles SET account_role = 'admin' WHERE owner_id = v_attacker_uid;
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.1 TEST FAIL: Non-admin escalated account_role to admin (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    INSERT INTO public.sarvex_admin_allowlist (id, user_id, email)
    VALUES (gen_random_uuid(), v_attacker_uid, 'v41-attacker@example.test');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.1 TEST FAIL: Authenticated user inserted into sarvex_admin_allowlist (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    INSERT INTO public.categories (id, name, slug, icon)
    VALUES ('v41-unauth-cat', 'Unauth Cat', 'v41-unauth-cat', 'Tag');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Non-admin inserted into categories (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    INSERT INTO public.banners (id, tag, title, subtitle, cta_text, cta_action, theme, sort_order, is_active)
    VALUES (gen_random_uuid(), 'T', 'Unauth Banner', 'Sub', 'Go', 'explore', 'blue', 1, TRUE);
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Non-admin inserted into banners (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    INSERT INTO public.seller_payouts (id, seller_shop_id, gross_amount, commission_amount, net_payable, payout_status)
    VALUES (gen_random_uuid(), v_shop1_id, 100.00, 10.00, 90.00, 'settled');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Non-admin inserted into seller_payouts (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    INSERT INTO public.admin_audit_logs (id, action, target_table)
    VALUES (gen_random_uuid(), 'tamper', 'orders');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Non-admin inserted into admin_audit_logs (state=%)', v_sqlstate;
  END IF;

  -- Non-allowlisted user cannot claim admin seat
  v_res := public.claim_sarvex_admin_seat();
  IF COALESCE((v_res ->> 'success')::boolean, TRUE) IS DISTINCT FROM FALSE
     OR (v_res ->> 'code') IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Non-allowlisted user claimed admin seat or wrong code: %', v_res;
  END IF;

  -- Seller 2 cannot self-feature or set SARVEX Assured badge on own product
  PERFORM set_config('request.jwt.claim.sub', v_seller2_uid::text, true);
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    UPDATE public.products SET is_featured = TRUE WHERE id = v_prod2_id;
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Non-admin seller toggled is_featured (state=%)', v_sqlstate;
  END IF;

  -- Seller 1 cannot mutate Seller 2's product or storage folder
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    UPDATE public.products SET price_inr = 1.00 WHERE id = v_prod2_id;
    GET DIAGNOSTICS v_cnt = ROW_COUNT;
    IF v_cnt = 0 THEN
      v_blocked := TRUE;
      v_sqlstate := '42501';
    END IF;
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Seller 1 modified Seller 2 product (state=%)', v_sqlstate;
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_policies
    WHERE schemaname = 'storage' AND tablename = 'objects'
      AND policyname = 'Approved sellers upload product images'
  ) THEN
    v_blocked := FALSE; v_sqlstate := NULL;
    BEGIN
      INSERT INTO storage.objects (id, bucket_id, name, owner)
      VALUES (gen_random_uuid(), 'product-images', v_seller2_uid::text || '/cross-seller.jpg', v_seller1_uid);
    EXCEPTION WHEN OTHERS THEN
      v_blocked := TRUE;
      GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
    END;
    IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
      RAISE EXCEPTION 'V4.1.3 TEST FAIL: Seller 1 uploaded into Seller 2 product-images folder (state=%)', v_sqlstate;
    END IF;
  END IF;

  PERFORM set_config('request.jwt.claim.sub', v_attacker_uid::text, true);
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM sarvex_internal.reconcile_quarantined_order(gen_random_uuid(), 'authenticated attempt');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.1 TEST FAIL: Authenticated user accessed reconcile_quarantined_order (state=%)', v_sqlstate;
  END IF;

  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);

  RAISE NOTICE '=== [4/9] Option A Immutable Order Total & Multi-Seller Partial Cancellation ===';
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);

  v_res := public.place_sarvex_order(
    'V41 Buyer', '9876543210', 'v41-customer@example.test',
    '42 Residency Road', 'Bengaluru', 'Karnataka', '560025',
    jsonb_build_array(
      jsonb_build_object('product_id', v_prod1_id, 'quantity', 2),
      jsonb_build_object('product_id', v_prod2_id, 'quantity', 1)
    ),
    'v41-multi-seller-order-1'
  );
  v_order1_id := (v_res ->> 'order_id')::uuid;

  SELECT total_amount, active_total_amount, cancelled_amount, financial_reconciliation_status
  INTO v_total, v_active, v_cancelled, v_recon
  FROM public.orders WHERE id = v_order1_id;

  IF v_total <> 2101.00 OR v_active <> 2101.00 OR v_cancelled <> 0.00 OR v_recon <> 'reconciled' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Order 1 Option A initial totals mismatch: total=%, active=%, cancelled=%, recon=%',
      v_total, v_active, v_cancelled, v_recon;
  END IF;

  SELECT id INTO v_item1a_id FROM public.order_items WHERE order_id = v_order1_id AND product_id = v_prod1_id;
  SELECT id INTO v_item1b_id FROM public.order_items WHERE order_id = v_order1_id AND product_id = v_prod2_id;

  -- Direct total_amount tampering must fail
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    UPDATE public.orders SET total_amount = 1.00 WHERE id = v_order1_id;
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Direct orders UPDATE succeeded for authenticated caller (state=%)', v_sqlstate;
  END IF;

  -- Attacker cannot cancel customer item
  PERFORM set_config('request.jwt.claim.sub', v_attacker_uid::text, true);
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.cancel_sarvex_order_item(v_item1a_id);
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Attacker cancelled another customer item (state=%)', v_sqlstate;
  END IF;

  -- Customer cancels ONLY Item 1A (Seller 1) -> stock restored to 20, total_amount stays 2101.00, active=1200.00, cancelled=901.00
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);
  v_res := public.cancel_sarvex_order_item(v_item1a_id);

  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);

  SELECT stock_quantity INTO v_stock FROM public.products WHERE id = v_prod1_id;
  SELECT total_amount, active_total_amount, cancelled_amount, status
  INTO v_total, v_active, v_cancelled, v_status
  FROM public.orders WHERE id = v_order1_id;

  IF v_stock <> 20 OR v_total <> 2101.00 OR v_active <> 1200.00 OR v_cancelled <> 901.00 OR v_status <> 'placed' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Partial customer cancel mismatch: stock=%, total=%, active=%, cancelled=%, status=%',
      v_stock, v_total, v_active, v_cancelled, v_status;
  END IF;

  -- Seller 2 confirms Item 1B and then cancels Item 1B in confirmed state -> stock restored to 15, active=0, cancelled=2101, order=cancelled
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_seller2_uid::text, true);

  v_res := public.update_sarvex_order_items_status(ARRAY[v_item1b_id], 'confirmed');
  v_res := public.cancel_sarvex_order_item(v_item1b_id);

  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);

  SELECT stock_quantity INTO v_stock FROM public.products WHERE id = v_prod2_id;
  SELECT total_amount, active_total_amount, cancelled_amount, status
  INTO v_total, v_active, v_cancelled, v_status
  FROM public.orders WHERE id = v_order1_id;

  IF v_stock <> 15 OR v_total <> 2101.00 OR v_active <> 0.00 OR v_cancelled <> 2101.00 OR v_status <> 'cancelled' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Remaining seller confirmed cancel mismatch: stock=%, total=%, active=%, cancelled=%, status=%',
      v_stock, v_total, v_active, v_cancelled, v_status;
  END IF;

  RAISE NOTICE '=== [5/9] Strict Seller Transitions, Idempotent No-op & Terminal Batch Rejection ===';
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);

  v_res := public.place_sarvex_order(
    'V41 Buyer', '9876543210', 'v41-customer@example.test',
    '42 Residency Road', 'Bengaluru', 'Karnataka', '560025',
    jsonb_build_array(
      jsonb_build_object('product_id', v_prod1_id, 'quantity', 1),
      jsonb_build_object('product_id', v_prod2_id, 'quantity', 1)
    ),
    'v41-multi-seller-order-2'
  );
  v_order2_id := (v_res ->> 'order_id')::uuid;
  SELECT id INTO v_item2a_id FROM public.order_items WHERE order_id = v_order2_id AND product_id = v_prod1_id;
  SELECT id INTO v_item2b_id FROM public.order_items WHERE order_id = v_order2_id AND product_id = v_prod2_id;

  -- Idempotency check: same key + same payload returns cached order without double-decrementing stock
  v_res := public.place_sarvex_order(
    'V41 Buyer', '9876543210', 'v41-customer@example.test',
    '42 Residency Road', 'Bengaluru', 'Karnataka', '560025',
    jsonb_build_array(
      jsonb_build_object('product_id', v_prod1_id, 'quantity', 1),
      jsonb_build_object('product_id', v_prod2_id, 'quantity', 1)
    ),
    'v41-multi-seller-order-2'
  );
  IF (v_res ->> 'order_id')::uuid IS DISTINCT FROM v_order2_id THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Idempotent replay created duplicate order (%)', v_res;
  END IF;
  SELECT stock_quantity INTO v_stock FROM public.products WHERE id = v_prod1_id;
  IF v_stock <> 19 THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Idempotent replay decremented stock twice (expected 19, got %)', v_stock;
  END IF;

  -- Idempotency conflict: same key + altered payload must fail (42804)
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.place_sarvex_order(
      'V41 Buyer', '9876543210', 'v41-customer@example.test',
      '42 Residency Road', 'Bengaluru', 'Karnataka', '560025',
      jsonb_build_array(
        jsonb_build_object('product_id', v_prod1_id, 'quantity', 2)
      ),
      'v41-multi-seller-order-2'
    );
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42804' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Reused idempotency key with altered payload did not fail with 42804 (state=%)', v_sqlstate;
  END IF;

  -- Cross-seller item isolation: Seller 1 CANNOT act on Seller 2's item (42501)
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.update_sarvex_order_items_status(ARRAY[v_item2b_id], 'confirmed');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Seller 1 confirmed Seller 2 item (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.cancel_sarvex_order_item(v_item2b_id);
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Seller 1 cancelled Seller 2 item (state=%)', v_sqlstate;
  END IF;

  -- Seller 1 tries placed -> packed shortcut (must fail 22023)
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.update_sarvex_order_items_status(ARRAY[v_item2a_id], 'packed');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '22023' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Seller shortcut placed->packed was not rejected with 22023 (state=%)', v_sqlstate;
  END IF;

  -- Seller 1: placed -> confirmed
  v_res := public.update_sarvex_order_items_status(ARRAY[v_item2a_id], 'confirmed');
  -- Seller 1 tries confirmed -> shipped shortcut (MUST FAIL 22023)
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.update_sarvex_order_items_status(ARRAY[v_item2a_id], 'shipped');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '22023' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Seller shortcut confirmed->shipped was not rejected with 22023 (state=%)', v_sqlstate;
  END IF;

  -- Seller 1 idempotent repeat ('confirmed' -> 'confirmed') must return updated_count=0, noop_count=1
  v_res := public.update_sarvex_order_items_status(ARRAY[v_item2a_id], 'confirmed');
  IF (v_res ->> 'updated_count')::int <> 0 OR (v_res ->> 'noop_count')::int <> 1 THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Expected idempotent no-op (0 updated, 1 noop), got %', v_res;
  END IF;

  -- Strict fulfillment: confirmed -> packed -> shipped
  v_res := public.update_sarvex_order_items_status(ARRAY[v_item2a_id], 'packed');
  v_res := public.update_sarvex_order_items_status(ARRAY[v_item2a_id], 'shipped');

  -- Customer & Seller1 CANNOT cancel shipped item (22023)
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.cancel_sarvex_order_item(v_item2a_id);
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '22023' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Seller cancelled shipped item (state=%)', v_sqlstate;
  END IF;

  -- Admin advances Item 2A shipped -> delivered
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  v_res := public.update_sarvex_order_items_status(ARRAY[v_item2a_id], 'delivered');

  -- Batch touching terminal delivered item 2A + active item 2B must reject ENTIRE batch (22023), leaving 2B untouched!
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.update_sarvex_order_items_status(ARRAY[v_item2a_id, v_item2b_id], 'confirmed');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '22023' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Batch touching terminal item did not fail with 22023 (state=%)', v_sqlstate;
  END IF;

  -- Admin also CANNOT repeat terminal 'delivered' on item 2A (Rule 4)
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.update_sarvex_order_items_status(ARRAY[v_item2a_id], 'delivered');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '22023' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Repeating terminal delivered status did not fail with 22023 (state=%)', v_sqlstate;
  END IF;

  -- Admin CANNOT cancel terminal 'delivered' item 2A (22023)
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.cancel_sarvex_order_item(v_item2a_id);
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '22023' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Admin cancelled delivered item (state=%)', v_sqlstate;
  END IF;

  -- Admin CAN cancel active packed/confirmed item 2B & cannot double-cancel item 2B
  PERFORM public.update_sarvex_order_items_status(ARRAY[v_item2b_id], 'packed');
  PERFORM public.cancel_sarvex_order_item(v_item2b_id);

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.cancel_sarvex_order_item(v_item2b_id);
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '22023' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Double cancellation of already-cancelled item did not fail with 22023 (state=%)', v_sqlstate;
  END IF;

  -- Verify V4.1.3 vote_review_helpful functional flow (verified buyer posts review -> non-author votes -> author self-vote & duplicate blocked)
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);
  INSERT INTO public.reviews (id, product_id, customer_id, customer_name, rating, title, comment)
  VALUES ('b4100000-0000-4000-8000-000000000801', v_prod1_id, v_customer_uid, 'V41 Buyer', 5, 'Solid Router', 'Works cleanly.')
  ON CONFLICT (id) DO NOTHING;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.vote_review_helpful('b4100000-0000-4000-8000-000000000801');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Author voted own review as helpful (state=%)', v_sqlstate;
  END IF;

  PERFORM set_config('request.jwt.claim.sub', v_seller2_uid::text, true);
  IF public.vote_review_helpful('b4100000-0000-4000-8000-000000000801') <> 1 THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Helpful vote did not increment helpful_count to 1';
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.vote_review_helpful('b4100000-0000-4000-8000-000000000801');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '23505' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Duplicate helpful vote was not rejected with 23505 (state=%)', v_sqlstate;
  END IF;
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);

  RAISE NOTICE '=== [6/9] Direct order_items Update Rejection ===';
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    UPDATE public.order_items SET item_status = 'delivered' WHERE id = v_item2a_id;
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Direct order_items UPDATE succeeded (state=%)', v_sqlstate;
  END IF;

  RAISE NOTICE '=== [7/9] Soft Archive Visibility & Hard-Delete Block (23503) ===';
  -- Seller 1 soft-archives Product 1
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);
  UPDATE public.products SET is_archived = TRUE WHERE id = v_prod1_id;

  -- Buyer cannot see archived Product 1 or order it
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);
  SELECT count(*) INTO v_cnt FROM public.products WHERE id = v_prod1_id;
  IF v_cnt <> 0 THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Buyer saw soft-archived product %', v_prod1_id;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.place_sarvex_order(
      'V41 Buyer', '9876543210', 'v41-customer@example.test',
      '42 Residency Road', 'Bengaluru', 'Karnataka', '560025',
      jsonb_build_array(jsonb_build_object('product_id', v_prod1_id, 'quantity', 1)),
      'v41-archived-order-fail'
    );
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '22023' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Order placed against archived product (state=%)', v_sqlstate;
  END IF;

  -- Seller 1 tries to soft-archive shop -> check public.sellers view and get_approved_seller_profiles exclude it
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);
  UPDATE public.seller_shops SET is_archived = TRUE WHERE id = v_shop1_id;

  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);
  SELECT count(*) INTO v_cnt FROM public.sellers WHERE id = v_shop1_id;
  IF v_cnt <> 0 THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Archived shop remained visible in public.sellers view';
  END IF;
  SELECT count(*) INTO v_cnt FROM public.get_approved_seller_profiles() WHERE id = v_shop1_id;
  IF v_cnt <> 0 THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Archived shop remained visible in get_approved_seller_profiles()';
  END IF;
  -- Unarchived product of archived shop must also be hidden from buyer
  SELECT count(*) INTO v_cnt FROM public.products WHERE id = v_prod_unused_id;
  IF v_cnt <> 0 THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Product of archived shop remained visible to buyer';
  END IF;

  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);

  -- DBA attempt to hard DELETE referenced product/shop must hit 23503 trigger
  INSERT INTO sarvex_internal.maintenance_context (txid, backend_pid, operation, target_table, target_id)
  VALUES (txid_current(), pg_backend_pid(), 'v4_1_migration_backfill', NULL, NULL);

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    DELETE FROM public.products WHERE id = v_prod1_id;
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '23503' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Referenced product hard DELETE was not blocked with 23503 (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    DELETE FROM public.seller_shops WHERE id = v_shop1_id;
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '23503' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Referenced seller shop hard DELETE was not blocked with 23503 (state=%)', v_sqlstate;
  END IF;

  DELETE FROM sarvex_internal.maintenance_context
  WHERE txid = txid_current() AND backend_pid = pg_backend_pid() AND operation = 'v4_1_migration_backfill';

  RAISE NOTICE '=== [8/9] Quarantined Legacy Order Lockout & DBA Reconciliation ===';
  INSERT INTO sarvex_internal.maintenance_context (txid, backend_pid, operation, target_table, target_id)
  VALUES (txid_current(), pg_backend_pid(), 'v4_1_migration_backfill', NULL, NULL);

  INSERT INTO public.orders (
    id, order_code, customer_id, customer_name, customer_phone,
    shipping_address, city, state, pincode,
    total_amount, active_total_amount, cancelled_amount, financial_reconciliation_status,
    payment_method, status
  ) VALUES (
    v_q_order_id, 'SRX-V41-QUAR-001', v_customer_uid, 'Quarantined Buyer', '9876543210',
    '99 Legacy Lane', 'Mumbai', 'Maharashtra', '400001',
    999.00, 999.00, 0.00, 'quarantined_legacy_mismatch',
    'cod', 'placed'
  );

  INSERT INTO public.order_items (
    id, order_id, product_id, seller_shop_id, product_name, price_inr, quantity,
    commission_rate, commission_amount, seller_payable_amount, item_status
  ) VALUES (
    v_q_item_id, v_q_order_id, v_prod2_id, v_shop2_id, 'V41 Switch', 1200.00, 1,
    12.0, 144.00, 1056.00, 'placed'
  );

  DELETE FROM sarvex_internal.maintenance_context
  WHERE txid = txid_current() AND backend_pid = pg_backend_pid() AND operation = 'v4_1_migration_backfill';

  -- Customer & Admin cannot mutate quarantined order via normal RPCs
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.cancel_sarvex_order_item(v_q_item_id);
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '22023' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Quarantined order allowed cancel_sarvex_order_item (state=%)', v_sqlstate;
  END IF;

  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    PERFORM public.update_sarvex_order_items_status(ARRAY[v_q_item_id], 'confirmed');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '22023' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Quarantined order allowed update_sarvex_order_items_status (state=%)', v_sqlstate;
  END IF;

  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);

  -- DBA reconciles quarantined order cleanly
  v_res := sarvex_internal.reconcile_quarantined_order(v_q_order_id, 'Verified against line-item total during CI check');
  SELECT total_amount, active_total_amount, cancelled_amount, financial_reconciliation_status
  INTO v_total, v_active, v_cancelled, v_recon
  FROM public.orders WHERE id = v_q_order_id;

  IF v_total <> 1200.00 OR v_active <> 1200.00 OR v_cancelled <> 0.00 OR v_recon <> 'reconciled' THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Reconciled quarantined order totals mismatch: total=%, active=%, cancelled=%, recon=%',
      v_total, v_active, v_cancelled, v_recon;
  END IF;

  -- Now customer CAN cancel item on reconciled order
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);
  v_res := public.cancel_sarvex_order_item(v_q_item_id);
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);

  RAISE NOTICE '=== [8B/9] V4.1.1 Admin Product Archive Protection, Archived Shop Lock & Storage Guard ===';
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);

  -- Admin archives active Product 2 -> archived_by_admin MUST become TRUE
  UPDATE public.products SET is_archived = TRUE WHERE id = v_prod2_id;
  SELECT is_archived, archived_by_admin INTO v_blocked, v_admin_archived FROM public.products WHERE id = v_prod2_id;
  IF v_blocked IS DISTINCT FROM TRUE OR v_admin_archived IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'V4.1.1 TEST FAIL: Admin product archive did not set archived_by_admin=TRUE (archived=%, by_admin=%)',
      v_blocked, v_admin_archived;
  END IF;

  -- Active shop owner Seller 2 CANNOT unarchive or clear archived_by_admin on admin-archived Product 2 (42501)
  PERFORM set_config('request.jwt.claim.sub', v_seller2_uid::text, true);
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    UPDATE public.products SET is_archived = FALSE WHERE id = v_prod2_id;
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.1 TEST FAIL: Seller unarchived an admin-archived product (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    UPDATE public.products SET archived_by_admin = FALSE WHERE id = v_prod2_id;
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.1 TEST FAIL: Seller altered archived_by_admin flag (state=%)', v_sqlstate;
  END IF;

  -- Admin CAN restore Product 2 -> resets archived_by_admin = FALSE
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);
  UPDATE public.products SET is_archived = FALSE WHERE id = v_prod2_id;
  SELECT is_archived, archived_by_admin INTO v_blocked, v_admin_archived FROM public.products WHERE id = v_prod2_id;
  IF v_blocked IS DISTINCT FROM FALSE OR v_admin_archived IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'V4.1.1 TEST FAIL: Admin restore did not reset archived_by_admin=FALSE (archived=%, by_admin=%)',
      v_blocked, v_admin_archived;
  END IF;

  -- Archived shop owner Seller 1 (v_shop1_id archived in [7/9]) CANNOT insert/update/unarchive products (42501)
  PERFORM set_config('request.jwt.claim.sub', v_seller1_uid::text, true);
  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    INSERT INTO public.products (id, seller_shop_id, category, product_name, price_inr, mrp, stock_quantity)
    VALUES (gen_random_uuid(), v_shop1_id, 'v41-electronics', 'Blocked Archived Shop Item', 100.00, 120.00, 5);
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.1 TEST FAIL: Archived shop owner inserted new product (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    UPDATE public.products SET price_inr = 250.00 WHERE id = v_prod_unused_id;
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.1 TEST FAIL: Archived shop owner updated existing product (state=%)', v_sqlstate;
  END IF;

  v_blocked := FALSE; v_sqlstate := NULL;
  BEGIN
    UPDATE public.products SET is_archived = FALSE WHERE id = v_prod1_id;
  EXCEPTION WHEN OTHERS THEN
    v_blocked := TRUE;
    GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
  END;
  IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.1 TEST FAIL: Archived shop owner restored own product (state=%)', v_sqlstate;
  END IF;

  -- Storage guard while writes enabled: archived shop owner blocked from BOTH product-images AND seller-kyc-documents;
  -- unknown bucket denied (V4.1.3); active Seller 2 allowed on product-images & KYC initial insert.
  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_policies
    WHERE schemaname = 'storage' AND tablename = 'objects'
      AND policyname = 'SARVEX write freeze and active shop guard (INSERT)'
  ) THEN
    -- Unknown bucket ID must return FALSE
    IF public.can_write_marketplace_storage_object('unknown-bucket') IS DISTINCT FROM FALSE THEN
      RAISE EXCEPTION 'V4.1.3 TEST FAIL: can_write_marketplace_storage_object allowed unknown bucket!';
    END IF;

    -- Archived shop owner blocked on product-images
    v_blocked := FALSE; v_sqlstate := NULL;
    BEGIN
      INSERT INTO storage.objects (id, bucket_id, name, owner)
      VALUES (gen_random_uuid(), 'product-images', v_seller1_uid::text || '/archived-shop.jpg', v_seller1_uid);
    EXCEPTION WHEN OTHERS THEN
      v_blocked := TRUE;
      GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
    END;
    IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
      RAISE EXCEPTION 'V4.1.1 TEST FAIL: Archived shop owner uploaded to product-images storage (state=%)', v_sqlstate;
    END IF;

    -- Archived shop owner blocked on seller-kyc-documents (V4.1.3)
    v_blocked := FALSE; v_sqlstate := NULL;
    BEGIN
      INSERT INTO storage.objects (id, bucket_id, name, owner)
      VALUES (gen_random_uuid(), 'seller-kyc-documents', v_seller1_uid::text || '/archived-kyc.pdf', v_seller1_uid);
    EXCEPTION WHEN OTHERS THEN
      v_blocked := TRUE;
      GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
    END;
    IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
      RAISE EXCEPTION 'V4.1.3 TEST FAIL: Archived shop owner uploaded to seller-kyc-documents storage (state=%)', v_sqlstate;
    END IF;

    -- Active approved Seller 2 CANNOT write unknown/NULL bucket, CAN insert product-images + initial seller-kyc-documents objects
    PERFORM set_config('request.jwt.claim.sub', v_seller2_uid::text, true);
    IF public.can_write_marketplace_storage_object('unknown-bucket') IS DISTINCT FROM FALSE
       OR public.can_write_marketplace_storage_object(NULL) IS DISTINCT FROM FALSE THEN
      RAISE EXCEPTION 'V4.1.5 TEST FAIL: Active approved seller was allowed to write unknown or NULL storage bucket!';
    END IF;
    INSERT INTO storage.objects (id, bucket_id, name, owner, metadata)
    VALUES
      ('b4100000-0000-4000-8000-000000000911', 'product-images', v_seller2_uid::text || '/active-ok.jpg', v_seller2_uid, '{"tag":"orig"}'::jsonb),
      ('b4100000-0000-4000-8000-000000000912', 'seller-kyc-documents', v_seller2_uid::text || '/active-kyc.pdf', v_seller2_uid, '{"tag":"orig"}'::jsonb)
    ON CONFLICT (bucket_id, name) DO NOTHING;

    -- Pending/customer user CAN upload KYC, update/delete before approval
    PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);
    INSERT INTO storage.objects (id, bucket_id, name, owner, metadata)
    VALUES ('b4100000-0000-4000-8000-000000000913', 'seller-kyc-documents', v_customer_uid::text || '/pending-kyc.pdf', v_customer_uid, '{"tag":"orig"}'::jsonb)
    ON CONFLICT (bucket_id, name) DO NOTHING;
  END IF;

  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);

  RAISE NOTICE '=== [8C/9] V4.1.3 ADMIN_HUMAN Storage Allowlist & Hardened claim_sarvex_admin_seat() ===';
  -- 8C-1: ADMIN_HUMAN must still reject unknown/NULL buckets while allowing approved marketplace buckets when writes are enabled
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_admin_uid::text, true);

  IF public.is_sarvex_admin() IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Expected v_admin_uid to resolve as ADMIN_HUMAN';
  END IF;

  IF public.can_write_marketplace_storage_object('unknown-bucket') IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: ADMIN_HUMAN was allowed to write unknown-bucket!';
  END IF;

  IF public.can_write_marketplace_storage_object(NULL) IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: ADMIN_HUMAN was allowed to write NULL bucket!';
  END IF;

  IF public.can_write_marketplace_storage_object('product-images') IS DISTINCT FROM TRUE
     OR public.can_write_marketplace_storage_object('seller-kyc-documents') IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: ADMIN_HUMAN denied legitimate SARVEX storage bucket while writes enabled';
  END IF;

  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);

  -- 8C-2: Seed isolated allowlist seats & auth users (writes are enabled so on_auth_user_created_sarvex runs naturally)
  INSERT INTO auth.users (id, email, email_confirmed_at, deleted_at, raw_user_meta_data)
  VALUES
    (v_claim_uid,       'v413-claim-admin@example.test',       NOW(), NULL,  '{"full_name":"V413 Claim Admin"}'::jsonb),
    (v_deleted_uid,     'v413-deleted-admin@example.test',     NOW(), NOW(), '{"full_name":"V413 Deleted Admin"}'::jsonb),
    (v_unconfirmed_uid, 'v415-unconfirmed-admin@example.test', NULL,  NULL,  '{"full_name":"V415 Unconfirmed Admin"}'::jsonb)
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.sarvex_admin_allowlist (id, user_id, email)
  VALUES
    (v_claim_seat_id,       NULL, '  V413-Claim-Admin@example.test  '),
    (v_deleted_seat_id,     NULL, 'v413-deleted-admin@example.test'),
    (v_unconfirmed_seat_id, NULL, 'v415-unconfirmed-admin@example.test')
  ON CONFLICT DO NOTHING;

  -- First successful claim by verified, non-deleted allowlisted user
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_claim_uid::text, true);

  v_res := public.claim_sarvex_admin_seat();
  IF COALESCE((v_res ->> 'success')::boolean, FALSE) IS DISTINCT FROM TRUE
     OR COALESCE((v_res ->> 'already_claimed')::boolean, TRUE) IS DISTINCT FROM FALSE
     OR NULLIF(v_res ->> 'seat_id', '')::uuid IS DISTINCT FROM v_claim_seat_id THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: First valid claim_sarvex_admin_seat() failed: %', v_res;
  END IF;

  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);

  SELECT user_id INTO v_seat_bound_uid
  FROM public.sarvex_admin_allowlist
  WHERE id = v_claim_seat_id;

  SELECT account_role INTO v_claimed_role
  FROM public.customer_profiles
  WHERE owner_id = v_claim_uid;

  IF v_seat_bound_uid IS DISTINCT FROM v_claim_uid OR v_claimed_role IS DISTINCT FROM 'admin' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Claim binding/role sync mismatch (user_id=%, account_role=%)',
      v_seat_bound_uid, v_claimed_role;
  END IF;

  -- Idempotent re-claim by the same user
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_claim_uid::text, true);

  IF public.is_sarvex_admin() IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Claimed admin user failed is_sarvex_admin() check';
  END IF;

  v_res := public.claim_sarvex_admin_seat();
  IF COALESCE((v_res ->> 'success')::boolean, FALSE) IS DISTINCT FROM TRUE
     OR COALESCE((v_res ->> 'already_claimed')::boolean, FALSE) IS DISTINCT FROM TRUE
     OR NULLIF(v_res ->> 'seat_id', '')::uuid IS DISTINCT FROM v_claim_seat_id THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Idempotent re-claim of claim_sarvex_admin_seat() failed: %', v_res;
  END IF;

  -- Soft-deleted auth.users record (deleted_at IS NOT NULL) must be rejected fail-closed
  PERFORM set_config('request.jwt.claim.sub', v_deleted_uid::text, true);
  v_res := public.claim_sarvex_admin_seat();
  IF COALESCE((v_res ->> 'success')::boolean, TRUE) IS DISTINCT FROM FALSE
     OR (v_res ->> 'code') IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Soft-deleted auth.users account was not rejected with 42501: %', v_res;
  END IF;

  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);

  SELECT user_id INTO v_seat_bound_uid
  FROM public.sarvex_admin_allowlist
  WHERE id = v_deleted_seat_id;

  SELECT account_role INTO v_claimed_role
  FROM public.customer_profiles
  WHERE owner_id = v_deleted_uid;

  IF v_seat_bound_uid IS NOT NULL OR v_claimed_role IS DISTINCT FROM 'customer' THEN
    RAISE EXCEPTION 'V4.1.3 TEST FAIL: Soft-deleted user mutated allowlist or profile role (user_id=%, role=%)',
      v_seat_bound_uid, v_claimed_role;
  END IF;

  -- Unconfirmed email account (email_confirmed_at IS NULL) must be rejected fail-closed
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_unconfirmed_uid::text, true);
  v_res := public.claim_sarvex_admin_seat();
  IF COALESCE((v_res ->> 'success')::boolean, TRUE) IS DISTINCT FROM FALSE
     OR (v_res ->> 'code') IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 'V4.1.5 TEST FAIL: Unconfirmed email account was not rejected with 42501: %', v_res;
  END IF;

  RESET ROLE;
  PERFORM set_config('request.jwt.claim.role', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);

  SELECT user_id INTO v_seat_bound_uid
  FROM public.sarvex_admin_allowlist
  WHERE id = v_unconfirmed_seat_id;

  SELECT account_role INTO v_claimed_role
  FROM public.customer_profiles
  WHERE owner_id = v_unconfirmed_uid;

  IF v_seat_bound_uid IS NOT NULL OR v_claimed_role IS DISTINCT FROM 'customer' THEN
    RAISE EXCEPTION 'V4.1.5 TEST FAIL: Unconfirmed user mutated allowlist or profile role (user_id=%, role=%)',
      v_seat_bound_uid, v_claimed_role;
  END IF;

  -- Clean up isolated claim-test fixtures while writes are enabled (entire DO block also rolls back on any test failure)
  DELETE FROM public.customer_profiles WHERE owner_id IN (v_claim_uid, v_deleted_uid, v_unconfirmed_uid);
  DELETE FROM public.sarvex_admin_allowlist WHERE id IN (v_claim_seat_id, v_deleted_seat_id, v_unconfirmed_seat_id);
  DELETE FROM auth.users WHERE id IN (v_claim_uid, v_deleted_uid, v_unconfirmed_uid);

  RAISE NOTICE '=== [9/9] Restore Fail-Closed Write Freeze (FALSE) & Verify Storage INSERT/UPDATE/DELETE Freeze ===';
  UPDATE sarvex_internal.marketplace_runtime_controls
  SET marketplace_writes_enabled = FALSE,
      updated_at = NOW(),
      updated_reason = 'V4.1 CI test cleanup restored fail-closed write freeze'
  WHERE id = 1;

  v_runtime := public.get_marketplace_runtime_status();
  IF COALESCE((v_runtime ->> 'marketplace_writes_enabled')::boolean, TRUE) IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'V4.1 TEST FAIL: Failed to restore marketplace_writes_enabled = FALSE';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_policies
    WHERE schemaname = 'storage' AND tablename = 'objects'
      AND policyname = 'SARVEX write freeze and active shop guard (INSERT)'
  ) THEN
    SET LOCAL ROLE authenticated;
    PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
    PERFORM set_config('request.jwt.claim.sub', v_seller2_uid::text, true);

    -- INSERT blocked on both buckets (42501)
    v_blocked := FALSE; v_sqlstate := NULL;
    BEGIN
      INSERT INTO storage.objects (id, bucket_id, name, owner)
      VALUES (gen_random_uuid(), 'product-images', v_seller2_uid::text || '/frozen.jpg', v_seller2_uid);
    EXCEPTION WHEN OTHERS THEN
      v_blocked := TRUE;
      GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
    END;
    IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
      RAISE EXCEPTION 'V4.1.1 TEST FAIL: product-images storage upload succeeded while writes frozen (state=%)', v_sqlstate;
    END IF;

    v_blocked := FALSE; v_sqlstate := NULL;
    BEGIN
      INSERT INTO storage.objects (id, bucket_id, name, owner)
      VALUES (gen_random_uuid(), 'seller-kyc-documents', v_seller2_uid::text || '/frozen-kyc.pdf', v_seller2_uid);
    EXCEPTION WHEN OTHERS THEN
      v_blocked := TRUE;
      GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
    END;
    IF NOT v_blocked OR v_sqlstate IS DISTINCT FROM '42501' THEN
      RAISE EXCEPTION 'V4.1.1 TEST FAIL: seller-kyc-documents storage upload succeeded while writes frozen (state=%)', v_sqlstate;
    END IF;

    -- UPDATE and DELETE blocked by RESTRICTIVE policies during write freeze (0 rows affected OR 42501)
    v_blocked := FALSE;
    BEGIN
      UPDATE storage.objects
      SET metadata = '{"tag":"tampered"}'::jsonb
      WHERE id = 'b4100000-0000-4000-8000-000000000911';
      GET DIAGNOSTICS v_cnt = ROW_COUNT;
      IF v_cnt = 0 THEN v_blocked := TRUE; END IF;
    EXCEPTION WHEN insufficient_privilege THEN
      v_blocked := TRUE;
    END;
    IF NOT v_blocked THEN
      RAISE EXCEPTION 'V4.1.3 TEST FAIL: product-images UPDATE succeeded while writes frozen!';
    END IF;

    v_blocked := FALSE;
    BEGIN
      DELETE FROM storage.objects
      WHERE id = 'b4100000-0000-4000-8000-000000000911';
      GET DIAGNOSTICS v_cnt = ROW_COUNT;
      IF v_cnt = 0 THEN v_blocked := TRUE; END IF;
    EXCEPTION WHEN insufficient_privilege THEN
      v_blocked := TRUE;
    END;
    IF NOT v_blocked THEN
      RAISE EXCEPTION 'V4.1.3 TEST FAIL: product-images DELETE succeeded while writes frozen!';
    END IF;

    PERFORM set_config('request.jwt.claim.sub', v_customer_uid::text, true);
    v_blocked := FALSE;
    BEGIN
      UPDATE storage.objects
      SET metadata = '{"tag":"tampered"}'::jsonb
      WHERE id = 'b4100000-0000-4000-8000-000000000913';
      GET DIAGNOSTICS v_cnt = ROW_COUNT;
      IF v_cnt = 0 THEN v_blocked := TRUE; END IF;
    EXCEPTION WHEN insufficient_privilege THEN
      v_blocked := TRUE;
    END;
    IF NOT v_blocked THEN
      RAISE EXCEPTION 'V4.1.3 TEST FAIL: seller-kyc-documents UPDATE succeeded while writes frozen!';
    END IF;

    v_blocked := FALSE;
    BEGIN
      DELETE FROM storage.objects
      WHERE id = 'b4100000-0000-4000-8000-000000000913';
      GET DIAGNOSTICS v_cnt = ROW_COUNT;
      IF v_cnt = 0 THEN v_blocked := TRUE; END IF;
    EXCEPTION WHEN insufficient_privilege THEN
      v_blocked := TRUE;
    END;
    IF NOT v_blocked THEN
      RAISE EXCEPTION 'V4.1.3 TEST FAIL: seller-kyc-documents DELETE succeeded while writes frozen!';
    END IF;

    RESET ROLE;
    PERFORM set_config('request.jwt.claim.role', '', true);
    PERFORM set_config('request.jwt.claim.sub', '', true);
  END IF;

  RAISE NOTICE 'V4.1 / V4.1.1 / V4.1.2 / V4.1.3 SECURITY & FUNCTIONAL TEST SUITE PASSED CLEANLY.';
END $v4_1_sec_func$;
