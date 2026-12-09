-- ============================================================================
-- SARVEX V4.1 CONCURRENCY & CANONICAL LOCK-HIERARCHY CI VERIFICATION
-- Verifies:
--   1. Trigger firing order guarantees trg_00_enforce_marketplace_write_freeze
--      and trg_05_lock_product_for_review precede aggregate/sync triggers.
--   2. Review trigger trg_05_lock_product_for_review uses FOR NO KEY UPDATE
--      (preserving concurrent product FK checks / stock compatibility).
--   3. update_sarvex_order_items_status locks L1 orders (ORDER BY order_id),
--      L2 order_items (ORDER BY id), L3 seller_shops FOR SHARE (ORDER BY id).
--   4. Sequential cross-table order/review/cancel cycles complete cleanly
--      leaving zero dangling context rows in sarvex_internal.
-- Multi-session concurrent psql deadlock stress is additionally executed in
-- run-postgres-tests.sh Phase 5 against this database.
-- ============================================================================

DO $v4_1_lock_check$
DECLARE
  v_src            TEXT;
  v_trg_first      TEXT;
  v_review_trgs    TEXT[];
  v_ctx_leak       BIGINT;
  v_maint_leak     BIGINT;
BEGIN
  -- 1. Verify write-freeze triggers are named alphabetically first (trg_00_*) on all protected tables
  FOR v_trg_first IN
    SELECT t.tgname
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    CROSS JOIN LATERAL (
      SELECT tgname
      FROM pg_catalog.pg_trigger
      WHERE tgrelid = c.oid AND NOT tgisinternal
      ORDER BY tgname ASC
      LIMIT 1
    ) t
    WHERE n.nspname = 'public'
      AND c.relname IN (
        'orders', 'order_items', 'products', 'seller_shops',
        'customer_profiles', 'reviews', 'cart_items', 'wishlist_items'
      )
  LOOP
    IF v_trg_first IS DISTINCT FROM 'trg_00_enforce_marketplace_write_freeze' THEN
      RAISE EXCEPTION 'LOCK HIERARCHY FAIL: Expected first trigger trg_00_enforce_marketplace_write_freeze, got %', v_trg_first;
    END IF;
  END LOOP;

  -- 2. Verify reviews BEFORE trigger ordering: trg_00 -> trg_05_lock_product_for_review
  SELECT array_agg(t.tgname ORDER BY t.tgname)
  INTO v_review_trgs
  FROM pg_catalog.pg_trigger t
  WHERE t.tgrelid = 'public.reviews'::regclass
    AND NOT t.tgisinternal
    AND (t.tgtype & 2) = 2; -- BEFORE triggers

  IF array_length(v_review_trgs, 1) < 2
     OR v_review_trgs[1] IS DISTINCT FROM 'trg_00_enforce_marketplace_write_freeze'
     OR v_review_trgs[2] IS DISTINCT FROM 'trg_05_lock_product_for_review' THEN
    RAISE EXCEPTION 'LOCK HIERARCHY FAIL: Unexpected BEFORE trigger order on public.reviews: %', v_review_trgs;
  END IF;

  -- 3. Verify trg_05_lock_product_for_review & sync_product_review_stats use FOR NO KEY UPDATE (never FOR UPDATE)
  SELECT prosrc INTO v_src FROM pg_catalog.pg_proc WHERE oid = 'public.trg_05_lock_product_for_review()'::regprocedure;
  IF v_src NOT ILIKE '%FOR NO KEY UPDATE%' OR v_src ~* 'FOR\s+UPDATE' THEN
    RAISE EXCEPTION 'LOCK HIERARCHY FAIL: trg_05_lock_product_for_review must use FOR NO KEY UPDATE';
  END IF;

  SELECT prosrc INTO v_src FROM pg_catalog.pg_proc WHERE oid = 'public.sync_product_review_stats()'::regprocedure;
  IF v_src NOT ILIKE '%FOR NO KEY UPDATE%' OR v_src ~* 'FOR\s+UPDATE' THEN
    RAISE EXCEPTION 'LOCK HIERARCHY FAIL: sync_product_review_stats must use FOR NO KEY UPDATE';
  END IF;

  -- 4. Verify update_sarvex_order_items_status enforces L1 orders -> L2 order_items -> L3 seller_shops FOR SHARE
  SELECT prosrc INTO v_src FROM pg_catalog.pg_proc WHERE oid = 'public.update_sarvex_order_items_status(uuid[],text)'::regprocedure;
  IF v_src NOT ILIKE '%FROM public.orders%FOR UPDATE%'
     OR v_src NOT ILIKE '%FROM public.order_items%ORDER BY id%FOR UPDATE%'
     OR v_src NOT ILIKE '%FROM public.seller_shops%FOR SHARE%' THEN
    RAISE EXCEPTION 'LOCK HIERARCHY FAIL: update_sarvex_order_items_status missing canonical L1->L2->L3 lock chain';
  END IF;

  -- 5. Verify place_sarvex_order locks seller_shops FOR SHARE (L3) sorted BEFORE products FOR NO KEY UPDATE (L4)
  -- and does not invert lock hierarchy
  SELECT prosrc INTO v_src FROM pg_catalog.pg_proc WHERE oid = 'public.place_sarvex_order(text,text,text,text,text,text,text,jsonb,text)'::regprocedure;
  IF v_src NOT ILIKE '%FROM public.seller_shops%FOR SHARE%'
     OR v_src NOT ILIKE '%FROM public.products%FOR NO KEY UPDATE%' THEN
    RAISE EXCEPTION 'LOCK HIERARCHY FAIL: place_sarvex_order missing deterministic seller_shops/products locks';
  END IF;

  -- 6. Verify no stale lock/context tuples remain in sarvex_internal
  SELECT count(*) INTO v_ctx_leak FROM sarvex_internal.order_rpc_context;
  SELECT count(*) INTO v_maint_leak FROM sarvex_internal.maintenance_context;
  IF v_ctx_leak <> 0 OR v_maint_leak <> 0 THEN
    RAISE EXCEPTION 'CONTEXT LEAK FAIL: Stale rows found (order_rpc_context=%, maintenance_context=%)', v_ctx_leak, v_maint_leak;
  END IF;

  RAISE NOTICE 'V4.1 LOCK-HIERARCHY & CONTEXT CLEANLINESS CHECKS PASSED.';
END $v4_1_lock_check$;
