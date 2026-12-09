-- ============================================================================
-- SARVEX CI AUTHENTIC V3 PRE-V4 ASSERTIONS
-- Runs immediately after 00-supabase-runtime-stub.sql + authentic V3 #1..#5
-- (and BEFORE 06a/06b seed and BEFORE V4 migration).
-- Verifies exact pre-V4 catalog state on PostgreSQL 15 / 16 / 17.
-- ============================================================================

DO $v3_pre_v4_assert$
DECLARE
  v_table_count       bigint;
  v_v4_table_count    bigint;
  v_view_count        bigint;
  v_dup_policies      bigint;
  v_public_pol_count  bigint;
  v_storage_pol_count bigint;
  v_total_pol_count   bigint;
  v_bucket_count      bigint;
  v_row_count         bigint;
  v_reloptions        text[];
  v_priv              text;
  v_tbl               text;
BEGIN
  -- 1. Verify exact 12 public base tables exist and none of the 4 V4-only tables exist yet
  SELECT count(*) INTO v_table_count
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public'
    AND c.relkind = 'r'
    AND c.relname IN (
      'customer_profiles', 'seller_shops', 'products', 'cart_items',
      'orders', 'order_idempotency_keys', 'order_items', 'reviews',
      'review_helpful_votes', 'wishlist_items', 'categories', 'sarvex_admin_allowlist'
    );
  IF v_table_count <> 12 THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: Expected 12 public base tables, found %', v_table_count;
  END IF;

  SELECT count(*) INTO v_table_count
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public'
    AND c.relkind = 'r';
  IF v_table_count <> 12 THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: Expected exact total of 12 public base tables, found %', v_table_count;
  END IF;

  SELECT count(*) INTO v_v4_table_count
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public'
    AND c.relname IN ('customer_addresses', 'banners', 'seller_payouts', 'admin_audit_logs');
  IF v_v4_table_count <> 0 THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: Found % unexpected V4 table(s) before V4 migration', v_v4_table_count;
  END IF;

  IF EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname = 'sarvex_internal') THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: sarvex_internal schema already exists before V4 migration';
  END IF;

  -- 2. Verify exact 3 public views and their V3 #3 security options
  SELECT count(*) INTO v_view_count
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public'
    AND c.relkind = 'v';
  IF v_view_count <> 3 THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: Expected 3 public views, found %', v_view_count;
  END IF;

  SELECT c.reloptions INTO v_reloptions
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relname = 'profiles' AND c.relkind = 'v';
  IF v_reloptions IS NULL OR NOT ('security_invoker=true' = ANY(v_reloptions)) THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: public.profiles missing security_invoker=true (reloptions=%)', v_reloptions;
  END IF;

  SELECT c.reloptions INTO v_reloptions
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relname = 'sellers' AND c.relkind = 'v';
  IF v_reloptions IS NULL
     OR NOT ('security_barrier=true' = ANY(v_reloptions))
     OR NOT ('security_invoker=false' = ANY(v_reloptions)) THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: public.sellers unexpected V3 #3 reloptions=%', v_reloptions;
  END IF;

  SELECT c.reloptions INTO v_reloptions
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relname = 'seller_order_items_view' AND c.relkind = 'v';
  IF v_reloptions IS NULL
     OR NOT ('security_barrier=true' = ANY(v_reloptions))
     OR NOT ('security_invoker=false' = ANY(v_reloptions)) THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: public.seller_order_items_view unexpected V3 #3 reloptions=%', v_reloptions;
  END IF;

  -- 3. Verify zero duplicate policies and exact counts: 35 public + 10 storage.objects = 45 total
  SELECT count(*) INTO v_dup_policies
  FROM (
    SELECT schemaname, tablename, policyname
    FROM pg_policies
    WHERE schemaname IN ('public', 'storage')
    GROUP BY schemaname, tablename, policyname
    HAVING count(*) > 1
  ) dup;
  IF v_dup_policies > 0 THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: Found % duplicate policy name(s)', v_dup_policies;
  END IF;

  SELECT count(*) INTO v_public_pol_count
  FROM pg_policies
  WHERE schemaname = 'public'
    AND permissive = 'PERMISSIVE';
  IF v_public_pol_count <> 35 THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: Expected 35 public permissive policies, found %', v_public_pol_count;
  END IF;

  SELECT count(*) INTO v_storage_pol_count
  FROM pg_policies
  WHERE schemaname = 'storage'
    AND tablename = 'objects'
    AND permissive = 'PERMISSIVE';
  IF v_storage_pol_count <> 10 THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: Expected 10 storage.objects permissive policies, found %', v_storage_pol_count;
  END IF;

  v_total_pol_count := v_public_pol_count + v_storage_pol_count;
  IF v_total_pol_count <> 45 THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: Expected combined total 45 permissive policies (35 public + 10 storage), found %', v_total_pol_count;
  END IF;

  -- 4. Verify stale pre-V3 / pre-perf_v1 policies are absent
  IF EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'sarvex_admin_allowlist' AND policyname = 'Only admins view admin allowlist'
  ) OR EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'seller_shops' AND policyname = 'Public can view approved seller shops'
  ) OR EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'categories' AND policyname = 'Admins manage categories'
  ) OR EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'review_helpful_votes' AND policyname = 'Users can view review votes'
  ) THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: Unexpected stale pre-V3/pre-perf_v1 policy detected';
  END IF;

  -- 5. Verify pre-V4 function signatures (0-arg bootstrap present, 1-arg V4 bootstrap absent)
  IF to_regprocedure('public.bootstrap_first_admin()') IS NULL THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: 0-arg public.bootstrap_first_admin() missing';
  END IF;
  IF to_regprocedure('public.bootstrap_first_admin(text)') IS NOT NULL THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: V4 1-arg public.bootstrap_first_admin(text) already exists before V4';
  END IF;
  IF to_regprocedure('public.bootstrap_first_admin_for_user(uuid)') IS NULL THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: V3 #4 public.bootstrap_first_admin_for_user(uuid) missing';
  END IF;
  IF to_regprocedure('public.is_sarvex_admin()') IS NULL
     OR to_regprocedure('public.claim_sarvex_admin_seat()') IS NULL
     OR to_regprocedure('public.place_sarvex_order(text,text,text,text,text,text,text,jsonb)') IS NULL
     OR to_regprocedure('public.place_sarvex_order(text,text,text,text,text,text,text,jsonb,text)') IS NULL
     OR to_regprocedure('public.vote_review_helpful(uuid)') IS NULL
     OR to_regprocedure('public.protect_and_verify_review()') IS NULL
     OR to_regprocedure('public.sync_product_review_stats()') IS NULL
     OR to_regprocedure('public.sync_review_helpful_count()') IS NULL THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: One or more required V3 functions missing';
  END IF;

  -- 6. Verify V3 #5 perf_v1 index additions and duplicate index removals
  IF to_regclass('public.idx_order_idempotency_keys_order_id') IS NULL
     OR to_regclass('public.idx_order_items_product_id') IS NULL
     OR to_regclass('public.idx_wishlist_items_product_id') IS NULL THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: V3 #5 perf_v1 FK indexes missing';
  END IF;
  IF to_regclass('public.cart_items_owner_id_idx') IS NOT NULL
     OR to_regclass('public.products_category_idx') IS NOT NULL
     OR to_regclass('public.products_seller_shop_id_idx') IS NOT NULL THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: Duplicate non-constraint indexes not dropped by V3 #5';
  END IF;

  -- 7. Verify storage buckets configured by V3 #1
  SELECT count(*) INTO v_bucket_count
  FROM storage.buckets
  WHERE id IN ('product-images', 'seller-kyc-documents');
  IF v_bucket_count <> 2 THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: Expected 2 storage buckets, found %', v_bucket_count;
  END IF;

  -- 8. Verify V3 #3 revoked TRUNCATE, REFERENCES, TRIGGER individually from PUBLIC, anon, authenticated
  FOREACH v_tbl IN ARRAY ARRAY[
    'public.cart_items', 'public.categories', 'public.customer_profiles',
    'public.order_idempotency_keys', 'public.order_items', 'public.orders',
    'public.products', 'public.review_helpful_votes', 'public.reviews',
    'public.sarvex_admin_allowlist', 'public.seller_shops', 'public.wishlist_items'
  ] LOOP
    FOREACH v_priv IN ARRAY ARRAY['TRUNCATE', 'REFERENCES', 'TRIGGER'] LOOP
      IF has_table_privilege('public', v_tbl, v_priv)
         OR has_table_privilege('anon', v_tbl, v_priv)
         OR has_table_privilege('authenticated', v_tbl, v_priv) THEN
        RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: % retained % privilege for public/anon/authenticated', v_tbl, v_priv;
      END IF;
    END LOOP;
  END LOOP;

  -- Verify anon has zero table-level privileges on private tables/views
  FOREACH v_tbl IN ARRAY ARRAY[
    'public.seller_shops', 'public.customer_profiles', 'public.orders',
    'public.order_items', 'public.order_idempotency_keys',
    'public.review_helpful_votes', 'public.wishlist_items',
    'public.sarvex_admin_allowlist', 'public.profiles', 'public.seller_order_items_view'
  ] LOOP
    FOREACH v_priv IN ARRAY ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER'] LOOP
      IF has_table_privilege('anon', v_tbl, v_priv) OR has_table_privilege('public', v_tbl, v_priv) THEN
        RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: % exposed % to anon or PUBLIC', v_tbl, v_priv;
      END IF;
    END LOOP;
  END LOOP;

  -- 9. Confirm all 12 tables start empty before 06a/06b seeding
  SELECT
    (SELECT count(*) FROM public.sarvex_admin_allowlist) +
    (SELECT count(*) FROM public.customer_profiles) +
    (SELECT count(*) FROM public.seller_shops) +
    (SELECT count(*) FROM public.categories) +
    (SELECT count(*) FROM public.products) +
    (SELECT count(*) FROM public.cart_items) +
    (SELECT count(*) FROM public.wishlist_items) +
    (SELECT count(*) FROM public.orders) +
    (SELECT count(*) FROM public.order_items) +
    (SELECT count(*) FROM public.order_idempotency_keys) +
    (SELECT count(*) FROM public.reviews) +
    (SELECT count(*) FROM public.review_helpful_votes)
  INTO v_row_count;
  IF v_row_count <> 0 THEN
    RAISE EXCEPTION 'PRE-V4 VERIFY FAIL: Expected empty tables before seeding, found % total rows', v_row_count;
  END IF;

  RAISE NOTICE 'PRE-V4 AUTHENTIC ASSERTIONS PASSED (12 tables, 3 views, 35 public + 10 storage = 45 policies).';
END $v3_pre_v4_assert$;
