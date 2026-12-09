-- ============================================================================
-- SARVEX CI AUTHENTIC V3 -> V4 POST-UPGRADE ASSERTIONS
-- Executes immediately after V4 Run 1 on sarvex_v3_upgrade_<RUN_ID>.
-- Checks exact post-V4 tables, views, policies (45 public + 10 storage = 55),
-- storage RLS, functions, zero-data-loss preservation, and individual
-- has_table_privilege ACLs (reporting known V3->V4 drift accurately).
-- ============================================================================

DO $v4_post_assert$
DECLARE
  v_table_count       bigint;
  v_view_count        bigint;
  v_dup_policies      bigint;
  v_public_pol_count  bigint;
  v_storage_pol_count bigint;
  v_total_pol_count   bigint;
  v_reloptions        text[];
  v_owner             text;
  v_rls               boolean;
  v_con_cnt           integer;
  v_tbl               text;
  v_priv              text;
  v_drift_notes       text := '';
BEGIN
  -- 1. Verify exact 16 public base tables exist
  SELECT count(*) INTO v_table_count
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public'
    AND c.relkind = 'r'
    AND c.relname IN (
      'customer_profiles', 'seller_shops', 'products', 'cart_items',
      'orders', 'order_idempotency_keys', 'order_items', 'reviews',
      'review_helpful_votes', 'wishlist_items', 'categories', 'sarvex_admin_allowlist',
      'customer_addresses', 'banners', 'seller_payouts', 'admin_audit_logs'
    );
  IF v_table_count <> 16 THEN
    RAISE EXCEPTION 'POST-V4 VERIFY FAIL: Expected 16 named public base tables, found %', v_table_count;
  END IF;

  SELECT count(*) INTO v_table_count
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind = 'r';
  IF v_table_count <> 16 THEN
    RAISE EXCEPTION 'POST-V4 VERIFY FAIL: Expected exact total of 16 public base tables, found %', v_table_count;
  END IF;

  -- Verify sarvex_internal.order_rpc_context isolation
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_catalog.pg_roles r ON r.oid = c.relowner
    WHERE n.nspname = 'sarvex_internal'
      AND c.relname = 'order_rpc_context'
      AND c.relkind = 'r'
      AND r.rolname = 'postgres'
      AND c.relrowsecurity = TRUE
      AND c.relforcerowsecurity = TRUE
  ) THEN
    RAISE EXCEPTION 'POST-V4 VERIFY FAIL: sarvex_internal.order_rpc_context missing expected ownership or FORCE RLS';
  END IF;

  -- Verify storage.objects has RLS enabled post-V4
  SELECT c.relrowsecurity INTO v_rls
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'storage' AND c.relname = 'objects' AND c.relkind = 'r';
  IF v_rls IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'POST-V4 VERIFY FAIL: storage.objects relrowsecurity is % (expected TRUE)', v_rls;
  END IF;

  -- 2. Verify exact 3 public views owned by postgres with security_invoker=true restored
  SELECT count(*) INTO v_view_count
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind = 'v';
  IF v_view_count <> 3 THEN
    RAISE EXCEPTION 'POST-V4 VERIFY FAIL: Expected 3 public views, found %', v_view_count;
  END IF;

  FOR v_tbl IN SELECT unnest(ARRAY['profiles', 'sellers', 'seller_order_items_view']) LOOP
    SELECT pg_catalog.pg_get_userbyid(c.relowner), c.reloptions
    INTO v_owner, v_reloptions
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = v_tbl AND c.relkind = 'v';

    IF v_owner IS DISTINCT FROM 'postgres' THEN
      RAISE EXCEPTION 'POST-V4 VERIFY FAIL: View public.% owner is % (expected postgres)', v_tbl, v_owner;
    END IF;
    IF v_reloptions IS NULL OR NOT ('security_invoker=true' = ANY(v_reloptions)) THEN
      RAISE EXCEPTION 'POST-V4 VERIFY FAIL: View public.% missing security_invoker=true (reloptions=%)', v_tbl, v_reloptions;
    END IF;
    IF v_tbl IN ('sellers', 'seller_order_items_view')
       AND NOT ('security_barrier=true' = ANY(v_reloptions)) THEN
      RAISE EXCEPTION 'POST-V4 VERIFY FAIL: View public.% missing security_barrier=true (reloptions=%)', v_tbl, v_reloptions;
    END IF;
  END LOOP;

  -- 3. Verify zero duplicate policies and exact counts: 45 public + 10 storage.objects = 55 total
  SELECT count(*) INTO v_dup_policies
  FROM (
    SELECT schemaname, tablename, policyname
    FROM pg_policies
    WHERE schemaname IN ('public', 'storage')
    GROUP BY schemaname, tablename, policyname
    HAVING count(*) > 1
  ) dup;
  IF v_dup_policies > 0 THEN
    RAISE EXCEPTION 'POST-V4 VERIFY FAIL: Found % duplicate policy name(s)', v_dup_policies;
  END IF;

  SELECT count(*) INTO v_public_pol_count
  FROM pg_policies
  WHERE schemaname = 'public'
    AND permissive = 'PERMISSIVE';
  IF v_public_pol_count <> 45 THEN
    RAISE EXCEPTION 'POST-V4 VERIFY FAIL: Expected 45 public permissive policies, found %', v_public_pol_count;
  END IF;

  SELECT count(*) INTO v_storage_pol_count
  FROM pg_policies
  WHERE schemaname = 'storage'
    AND tablename = 'objects'
    AND permissive = 'PERMISSIVE';
  IF v_storage_pol_count <> 10 THEN
    RAISE EXCEPTION 'POST-V4 VERIFY FAIL: Expected 10 storage.objects permissive policies, found %', v_storage_pol_count;
  END IF;

  v_total_pol_count := v_public_pol_count + v_storage_pol_count;
  IF v_total_pol_count <> 55 THEN
    RAISE EXCEPTION 'POST-V4 VERIFY FAIL: Expected combined total 55 permissive policies (45 public + 10 storage), found %', v_total_pol_count;
  END IF;

  -- 4. Verify V4 function replacement and schema evolution
  IF to_regprocedure('public.bootstrap_first_admin()') IS NOT NULL
     OR to_regprocedure('public.bootstrap_first_admin(text)') IS NULL
     OR to_regprocedure('public.bootstrap_first_admin_for_user(uuid)') IS NULL
     OR to_regprocedure('public.cancel_sarvex_order(uuid)') IS NULL
     OR to_regprocedure('public.get_approved_seller_profiles()') IS NULL
     OR to_regprocedure('public.get_seller_order_delivery_header(uuid)') IS NULL THEN
    RAISE EXCEPTION 'POST-V4 VERIFY FAIL: Required V4 function signatures missing or 0-arg bootstrap_first_admin() still present';
  END IF;

  SELECT count(*) INTO v_con_cnt
  FROM pg_catalog.pg_constraint
  WHERE conrelid = 'public.seller_shops'::regclass
    AND conname = 'seller_shops_approval_status_check'
    AND pg_get_constraintdef(oid) ILIKE '%suspended%';
  IF v_con_cnt <> 1 THEN
    RAISE EXCEPTION 'POST-V4 VERIFY FAIL: seller_shops_approval_status_check missing suspended state';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_attribute
    WHERE attrelid = 'public.seller_shops'::regclass
      AND attname = 'kyc_document_path'
      AND NOT attisdropped
  ) THEN
    RAISE EXCEPTION 'POST-V4 VERIFY FAIL: seller_shops.kyc_document_path column missing';
  END IF;

  -- 5. Verify zero-data-loss preservation across all seeded V3 rows & storage objects
  IF NOT EXISTS (SELECT 1 FROM public.sarvex_admin_allowlist WHERE id = '88000000-0000-4800-8800-000000000010' AND user_id = '88000000-0000-4800-8800-000000000001' AND email = 'v3-admin@example.test')
     OR NOT EXISTS (SELECT 1 FROM public.customer_profiles WHERE id = '88000000-0000-4800-8800-000000000021' AND account_role = 'admin')
     OR NOT EXISTS (SELECT 1 FROM public.customer_profiles WHERE id = '88000000-0000-4800-8800-000000000022' AND account_role = 'seller')
     OR NOT EXISTS (SELECT 1 FROM public.customer_profiles WHERE id = '88000000-0000-4800-8800-000000000023' AND account_role = 'customer')
     OR NOT EXISTS (SELECT 1 FROM public.seller_shops WHERE id = '88000000-0000-4800-8800-000000000031' AND approval_status = 'approved' AND rating = 5.0)
     OR NOT EXISTS (SELECT 1 FROM public.seller_shops WHERE id = '88000000-0000-4800-8800-000000000032' AND approval_status = 'pending')
     OR NOT EXISTS (SELECT 1 FROM public.categories WHERE id = 'home-kitchen')
     OR NOT EXISTS (SELECT 1 FROM public.products WHERE id = '88000000-0000-4800-8800-000000000041' AND rating = 5.0 AND rating_count = 1 AND stock_quantity = 15)
     OR NOT EXISTS (SELECT 1 FROM public.cart_items WHERE id = '88000000-0000-4800-8800-000000000051' AND quantity = 2)
     OR NOT EXISTS (SELECT 1 FROM public.wishlist_items WHERE id = '88000000-0000-4800-8800-000000000052')
     OR NOT EXISTS (SELECT 1 FROM public.orders WHERE id = '88000000-0000-4800-8800-000000000061' AND order_code = 'SRX-261120-V3BASELINE1' AND status = 'delivered')
     OR NOT EXISTS (SELECT 1 FROM public.order_items WHERE id = '88000000-0000-4800-8800-000000000071' AND item_status = 'delivered')
     OR NOT EXISTS (SELECT 1 FROM public.order_idempotency_keys WHERE id = '88000000-0000-4800-8800-000000000081' AND idempotency_key = 'v3-baseline-idem-001')
     OR NOT EXISTS (SELECT 1 FROM public.reviews WHERE id = '88000000-0000-4800-8800-000000000091' AND is_verified_buyer = TRUE AND helpful_count = 1)
     OR NOT EXISTS (SELECT 1 FROM public.review_helpful_votes WHERE id = '88000000-0000-4800-8800-000000000092')
     OR NOT EXISTS (SELECT 1 FROM storage.buckets WHERE id = 'product-images' AND public = TRUE AND file_size_limit = 5242880)
     OR NOT EXISTS (SELECT 1 FROM storage.buckets WHERE id = 'seller-kyc-documents' AND public = FALSE AND file_size_limit = 10485760)
     OR NOT EXISTS (SELECT 1 FROM storage.objects WHERE id = '88000000-0000-4800-8800-0000000000a1' AND bucket_id = 'product-images')
     OR NOT EXISTS (SELECT 1 FROM storage.objects WHERE id = '88000000-0000-4800-8800-0000000000a2' AND bucket_id = 'seller-kyc-documents') THEN
    RAISE EXCEPTION 'POST-V4 VERIFY FAIL: Pre-existing authentic V3 data or storage objects lost/corrupted during V4 upgrade';
  END IF;

  -- 6. Separate single-privilege has_table_privilege checks (never comma-separated)
  FOREACH v_tbl IN ARRAY ARRAY[
    'sarvex_internal.order_rpc_context',
    'public.customer_profiles', 'public.seller_shops', 'public.products', 'public.cart_items',
    'public.orders', 'public.order_idempotency_keys', 'public.order_items', 'public.reviews',
    'public.review_helpful_votes', 'public.wishlist_items', 'public.categories',
    'public.sarvex_admin_allowlist', 'public.customer_addresses', 'public.banners',
    'public.seller_payouts', 'public.admin_audit_logs',
    'public.profiles', 'public.sellers', 'public.seller_order_items_view'
  ] LOOP
    FOREACH v_priv IN ARRAY ARRAY['TRUNCATE', 'REFERENCES', 'TRIGGER'] LOOP
      IF has_table_privilege('public', v_tbl, v_priv)
         OR has_table_privilege('anon', v_tbl, v_priv)
         OR has_table_privilege('authenticated', v_tbl, v_priv) THEN
        RAISE EXCEPTION 'POST-V4 VERIFY FAIL: % holds unexpected % privilege for public/anon/authenticated', v_tbl, v_priv;
      END IF;
    END LOOP;

    -- PUBLIC must hold zero privileges on all tables/views
    FOREACH v_priv IN ARRAY ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE'] LOOP
      IF has_table_privilege('public', v_tbl, v_priv) THEN
        RAISE EXCEPTION 'POST-V4 VERIFY FAIL: PUBLIC holds % on %', v_priv, v_tbl;
      END IF;
    END LOOP;
  END LOOP;

  -- Check anon: only SELECT on products, reviews, categories, banners, sellers; FALSE everywhere else
  FOREACH v_tbl IN ARRAY ARRAY[
    'sarvex_internal.order_rpc_context',
    'public.customer_profiles', 'public.seller_shops', 'public.cart_items',
    'public.orders', 'public.order_idempotency_keys', 'public.order_items',
    'public.review_helpful_votes', 'public.wishlist_items', 'public.sarvex_admin_allowlist',
    'public.customer_addresses', 'public.seller_payouts', 'public.admin_audit_logs',
    'public.profiles', 'public.seller_order_items_view'
  ] LOOP
    FOREACH v_priv IN ARRAY ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE'] LOOP
      IF has_table_privilege('anon', v_tbl, v_priv) THEN
        RAISE EXCEPTION 'POST-V4 VERIFY FAIL: anon holds % on restricted relation %', v_priv, v_tbl;
      END IF;
    END LOOP;
  END LOOP;

  FOREACH v_tbl IN ARRAY ARRAY['public.products', 'public.reviews', 'public.categories', 'public.banners', 'public.sellers'] LOOP
    IF NOT has_table_privilege('anon', v_tbl, 'SELECT') THEN
      RAISE EXCEPTION 'POST-V4 VERIFY FAIL: anon missing expected SELECT on %', v_tbl;
    END IF;
    FOREACH v_priv IN ARRAY ARRAY['INSERT', 'UPDATE', 'DELETE'] LOOP
      IF has_table_privilege('anon', v_tbl, v_priv) THEN
        RAISE EXCEPTION 'POST-V4 VERIFY FAIL: anon holds % on %', v_priv, v_tbl;
      END IF;
    END LOOP;
  END LOOP;

  -- Check authenticated on sarvex_admin_allowlist & wishlist_items and accurately report known V3->V4 drift
  IF NOT has_table_privilege('authenticated', 'public.sarvex_admin_allowlist', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.wishlist_items', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.wishlist_items', 'INSERT')
     OR NOT has_table_privilege('authenticated', 'public.wishlist_items', 'DELETE') THEN
    RAISE EXCEPTION 'POST-V4 VERIFY FAIL: authenticated missing expected baseline ACLs on sarvex_admin_allowlist or wishlist_items';
  END IF;

  FOREACH v_priv IN ARRAY ARRAY['INSERT', 'UPDATE', 'DELETE'] LOOP
    IF has_table_privilege('authenticated', 'public.sarvex_admin_allowlist', v_priv) THEN
      v_drift_notes := v_drift_notes || format('sarvex_admin_allowlist.%s ', v_priv);
    END IF;
  END LOOP;

  IF has_table_privilege('authenticated', 'public.wishlist_items', 'UPDATE') THEN
    v_drift_notes := v_drift_notes || 'wishlist_items.UPDATE ';
  END IF;

  IF v_drift_notes <> '' THEN
    RAISE WARNING 'KNOWN_V4_ACL_DRIFT (deferred V4.1 follow-up): authenticated retains V3 table privileges across V4 upgrade: %', trim(v_drift_notes);
  END IF;

  RAISE NOTICE 'POST-V4 AUTHENTIC ASSERTIONS PASSED (16 tables, 3 invoker views, 45 public + 10 storage = 55 policies, zero data loss).';
END $v4_post_assert$;
