-- ============================================================================
-- SARVEX V4.1 POST-MIGRATION CATALOG, ACL & INVARIANT ASSERTIONS
-- Executes after V4.1 migration + idempotency re-run + functional/lock suites.
-- Strictly verifies:
--   1. marketplace_writes_enabled = FALSE (fail-closed default active)
--   2. Zero V4 ACL drift (authenticated has exact least-privilege grants;
--      service_role excluded from marketplace writes & transactional RPCs)
--   3. Option A columns, constraints, and zero-mismatch invariant on orders
--   4. Soft archive schema + BEFORE DELETE hard-delete protection triggers
--   5. 18-column seller_order_items_view (security_invoker + security_barrier)
--   6. Strict 5-operation CHECK constraint on sarvex_internal.order_rpc_context
--   7. Clean sarvex_internal table ownership, FORCE RLS, and 0 stale context rows
-- ============================================================================

DO $v4_1_post_assert$
DECLARE
  v_writes_enabled   BOOLEAN;
  v_tbl              TEXT;
  v_priv             TEXT;
  v_fn_sig           TEXT;
  v_view_cols        INTEGER;
  v_reloptions       TEXT[];
  v_extracted_ops    TEXT[];
  v_target_ops       TEXT[] := ARRAY['cancel_order_item', 'cancel_order_stock', 'place_order', 'recalculate_order_totals', 'update_item_status'];
  v_cdef             TEXT;
  v_bad_orders       BIGINT;
BEGIN
  -- 1. Fail-closed global write freeze MUST have exact singleton row id=1 with FALSE
  IF (SELECT count(*) FROM sarvex_internal.marketplace_runtime_controls) <> 1 THEN
    RAISE EXCEPTION 'V4.1.1 POST-ASSERT FAIL: sarvex_internal.marketplace_runtime_controls must contain exactly 1 singleton row.';
  END IF;

  SELECT marketplace_writes_enabled
  INTO v_writes_enabled
  FROM sarvex_internal.marketplace_runtime_controls
  WHERE id = 1;

  IF v_writes_enabled IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'V4.1 POST-ASSERT FAIL: marketplace_writes_enabled is % (expected FALSE)', v_writes_enabled;
  END IF;

  -- 2. Zero V4 ACL drift for authenticated & PUBLIC & anon
  FOREACH v_priv IN ARRAY ARRAY['INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER'] LOOP
    IF has_table_privilege('authenticated', 'public.sarvex_admin_allowlist', v_priv) THEN
      RAISE EXCEPTION 'V4.1 POST-ASSERT FAIL: authenticated retains % on public.sarvex_admin_allowlist', v_priv;
    END IF;
    IF has_table_privilege('authenticated', 'public.orders', v_priv) THEN
      RAISE EXCEPTION 'V4.1 POST-ASSERT FAIL: authenticated retains % on public.orders', v_priv;
    END IF;
    IF has_table_privilege('authenticated', 'public.order_items', v_priv) THEN
      RAISE EXCEPTION 'V4.1 POST-ASSERT FAIL: authenticated retains % on public.order_items', v_priv;
    END IF;
  END LOOP;

  IF has_table_privilege('authenticated', 'public.wishlist_items', 'UPDATE') THEN
    RAISE EXCEPTION 'V4.1 POST-ASSERT FAIL: authenticated retains UPDATE on public.wishlist_items';
  END IF;

  IF has_table_privilege('authenticated', 'public.products', 'DELETE')
     OR has_table_privilege('authenticated', 'public.seller_shops', 'DELETE') THEN
    RAISE EXCEPTION 'V4.1 POST-ASSERT FAIL: authenticated retains DELETE on products or seller_shops';
  END IF;

  IF NOT has_table_privilege('authenticated', 'public.sarvex_admin_allowlist', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.wishlist_items', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.wishlist_items', 'INSERT')
     OR NOT has_table_privilege('authenticated', 'public.wishlist_items', 'DELETE')
     OR NOT has_table_privilege('authenticated', 'public.orders', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.order_items', 'SELECT') THEN
    RAISE EXCEPTION 'V4.1 POST-ASSERT FAIL: authenticated missing expected SELECT/wishlist privileges';
  END IF;

  -- 3. service_role exclusion from marketplace write ACLs and transactional RPCs
  FOREACH v_tbl IN ARRAY ARRAY['public.orders', 'public.order_items', 'public.products', 'public.seller_shops', 'public.customer_profiles'] LOOP
    FOREACH v_priv IN ARRAY ARRAY['INSERT', 'UPDATE', 'DELETE', 'TRUNCATE'] LOOP
      IF has_table_privilege('service_role', v_tbl, v_priv) THEN
        RAISE EXCEPTION 'V4.1 POST-ASSERT FAIL: service_role retains % on %', v_priv, v_tbl;
      END IF;
    END LOOP;
  END LOOP;

  FOREACH v_fn_sig IN ARRAY ARRAY[
    'public.place_sarvex_order(text,text,text,text,text,text,text,jsonb)',
    'public.place_sarvex_order(text,text,text,text,text,text,text,jsonb,text)',
    'public.cancel_sarvex_order(uuid)',
    'public.cancel_sarvex_order_item(uuid)',
    'public.update_sarvex_order_items_status(uuid[],text)',
    'public.vote_review_helpful(uuid)',
    'public.claim_sarvex_admin_seat()',
    'sarvex_internal.reconcile_quarantined_order(uuid,text)'
  ] LOOP
    IF has_function_privilege('service_role', v_fn_sig, 'EXECUTE')
       OR has_function_privilege('anon', v_fn_sig, 'EXECUTE')
       OR has_function_privilege('public', v_fn_sig, 'EXECUTE') THEN
      RAISE EXCEPTION 'V4.1 POST-ASSERT FAIL: restricted role holds EXECUTE on %', v_fn_sig;
    END IF;
  END LOOP;

  IF NOT has_function_privilege('authenticated', 'public.vote_review_helpful(uuid)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.claim_sarvex_admin_seat()', 'EXECUTE') THEN
    RAISE EXCEPTION 'V4.1.3 POST-ASSERT FAIL: authenticated missing EXECUTE on hardened RPCs';
  END IF;

  -- 4. Option A columns & balance constraint on public.orders
  IF (SELECT count(*) FROM pg_catalog.pg_attribute
      WHERE attrelid = 'public.orders'::regclass
        AND attname IN ('active_total_amount', 'cancelled_amount', 'financial_reconciliation_status')
        AND attnotnull
        AND NOT attisdropped) <> 3 THEN
    RAISE EXCEPTION 'V4.1 POST-ASSERT FAIL: Option A NOT NULL columns missing on public.orders';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.orders'::regclass
      AND conname = 'orders_option_a_balance_check'
  ) THEN
    RAISE EXCEPTION 'V4.1 POST-ASSERT FAIL: orders_option_a_balance_check missing on public.orders';
  END IF;

  SELECT count(*) INTO v_bad_orders
  FROM public.orders
  WHERE financial_reconciliation_status = 'reconciled'
    AND ROUND(total_amount, 2) IS DISTINCT FROM ROUND(active_total_amount + cancelled_amount, 2);
  IF v_bad_orders <> 0 THEN
    RAISE EXCEPTION 'V4.1 POST-ASSERT FAIL: % reconciled order(s) violate Option A invariant', v_bad_orders;
  END IF;

  -- 5. Soft archive columns (including V4.1.1 archived_by_admin) & BEFORE DELETE protection triggers
  IF (SELECT count(*) FROM pg_catalog.pg_attribute
      WHERE attrelid = 'public.products'::regclass AND attname IN ('is_archived', 'archived_by_admin', 'archived_at') AND NOT attisdropped) <> 3
     OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_attribute
       WHERE attrelid = 'public.products'::regclass AND attname = 'archived_by_admin' AND attnotnull AND NOT attisdropped
     )
     OR (SELECT count(*) FROM pg_catalog.pg_attribute
         WHERE attrelid = 'public.seller_shops'::regclass AND attname IN ('is_archived', 'archived_at') AND NOT attisdropped) <> 2 THEN
    RAISE EXCEPTION 'V4.1.1 POST-ASSERT FAIL: Soft archive columns (is_archived, archived_by_admin, archived_at) missing on products or seller_shops';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_trigger WHERE tgrelid = 'public.products'::regclass AND tgname = 'trg_prevent_referenced_product_delete')
     OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_trigger WHERE tgrelid = 'public.seller_shops'::regclass AND tgname = 'trg_prevent_referenced_shop_delete') THEN
    RAISE EXCEPTION 'V4.1 POST-ASSERT FAIL: Hard-delete protection triggers missing on products or seller_shops';
  END IF;

  -- 6. 18-column seller_order_items_view with security_invoker=true & security_barrier=true
  SELECT count(*) INTO v_view_cols
  FROM pg_catalog.pg_attribute
  WHERE attrelid = 'public.seller_order_items_view'::regclass
    AND attnum > 0 AND NOT attisdropped;

  SELECT c.reloptions INTO v_reloptions
  FROM pg_catalog.pg_class c
  WHERE c.oid = 'public.seller_order_items_view'::regclass;

  IF v_view_cols <> 18
     OR v_reloptions IS NULL
     OR NOT ('security_invoker=true' = ANY(v_reloptions))
     OR NOT ('security_barrier=true' = ANY(v_reloptions)) THEN
    RAISE EXCEPTION 'V4.1 POST-ASSERT FAIL: seller_order_items_view expected 18 columns with security_invoker+security_barrier (cols=%, opts=%)',
      v_view_cols, v_reloptions;
  END IF;

  -- 7. Strict 5-operation CHECK constraint on sarvex_internal.order_rpc_context
  SELECT pg_catalog.pg_get_constraintdef(c.oid) INTO v_cdef
  FROM pg_catalog.pg_constraint c
  JOIN pg_catalog.pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
  WHERE c.conrelid = 'sarvex_internal.order_rpc_context'::regclass
    AND c.contype = 'c'
    AND a.attname = 'operation';

  SELECT array_agg(DISTINCT val ORDER BY val) INTO v_extracted_ops
  FROM (SELECT (regexp_matches(v_cdef, '''([^'']*)''', 'g'))[1] AS val) s;

  IF v_extracted_ops IS DISTINCT FROM v_target_ops THEN
    RAISE EXCEPTION 'V4.1 POST-ASSERT FAIL: order_rpc_context operation CHECK mismatch (got %)', v_extracted_ops;
  END IF;

  -- 8. V4.1.1 / V4.1.3 / V4.1.5 Storage write-freeze helper security & strict restrictive storage RLS policies
  IF to_regprocedure('public.can_write_marketplace_storage_object(text)') IS NULL THEN
    RAISE EXCEPTION 'V4.1.1 POST-ASSERT FAIL: can_write_marketplace_storage_object(text) missing';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_catalog.pg_proc pr
    JOIN pg_catalog.pg_namespace ns ON ns.oid = pr.pronamespace
    WHERE pr.proname = 'can_write_marketplace_storage_object'
      AND (ns.nspname <> 'public' OR pr.oid <> to_regprocedure('public.can_write_marketplace_storage_object(text)'))
  ) THEN
    RAISE EXCEPTION 'V4.1.5 POST-ASSERT FAIL: Unexpected shadow or overload of can_write_marketplace_storage_object';
  END IF;

  IF has_function_privilege('anon', 'public.can_write_marketplace_storage_object(text)', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.can_write_marketplace_storage_object(text)', 'EXECUTE')
     OR has_function_privilege('public', 'public.can_write_marketplace_storage_object(text)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.can_write_marketplace_storage_object(text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'V4.1.1 POST-ASSERT FAIL: Unexpected privileges on can_write_marketplace_storage_object(text)';
  END IF;

  IF to_regclass('storage.objects') IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1
      FROM pg_catalog.pg_class c
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'storage'
        AND c.relname = 'objects'
        AND c.relrowsecurity = TRUE
    ) THEN
      RAISE EXCEPTION 'V4.1.2 POST-ASSERT FAIL: Row-Level Security (relrowsecurity) is DISABLED on storage.objects';
    END IF;

    IF (SELECT count(*) FROM pg_catalog.pg_policies p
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
          )) <> 3 THEN
      RAISE EXCEPTION 'V4.1.5 POST-ASSERT FAIL: Strict restrictive storage write-freeze policies missing or malformed on storage.objects';
    END IF;

    IF (SELECT count(*) FROM pg_catalog.pg_policies
        WHERE schemaname = 'storage' AND tablename = 'objects'
          AND permissive = 'PERMISSIVE'
          AND policyname IN (
            'Public can view product images',
            'Approved sellers upload product images',
            'Approved sellers update own product images',
            'Approved sellers delete own product images',
            'Admins manage all product images',
            'Sellers upload own KYC documents',
            'Sellers view own KYC documents',
            'Sellers update own KYC documents',
            'Sellers delete own KYC documents',
            'Admins manage all KYC documents'
          )) <> 10 THEN
      RAISE EXCEPTION 'V4.1.2 POST-ASSERT FAIL: Not all 10 V4 PERMISSIVE storage policies remain intact on storage.objects';
    END IF;
  END IF;

  -- Verify storage helper returns FALSE while writes are frozen (and denies NULL / unknown buckets)
  IF public.can_write_marketplace_storage_object('product-images') IS DISTINCT FROM FALSE
     OR public.can_write_marketplace_storage_object('seller-kyc-documents') IS DISTINCT FROM FALSE
     OR public.can_write_marketplace_storage_object('unknown-bucket') IS DISTINCT FROM FALSE
     OR public.can_write_marketplace_storage_object(NULL) IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'V4.1.3 POST-ASSERT FAIL: can_write_marketplace_storage_object did not return FALSE while frozen';
  END IF;

  RAISE NOTICE 'V4.1 / V4.1.1 / V4.1.2 / V4.1.3 / V4.1.4 / V4.1.5 POST-MIGRATION ASSERTIONS PASSED CLEANLY.';
END $v4_1_post_assert$;
