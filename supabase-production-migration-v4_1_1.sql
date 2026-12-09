-- ============================================================================
-- SARVEX INDIA: FORWARD-ONLY SECURITY REPAIR MIGRATION (V4.1.1)
-- Applies cleanly and idempotently on top of V4 + V4.1
-- (supabase-production-migration.sql + supabase-production-migration-v4_1.sql)
-- without modifying V4, V4.1, or authentic V3 baseline files.
--
-- Repairs closed in V4.1.1:
--   1. Admin-archived product flag (public.products.archived_by_admin) prevents
--      non-admin sellers from restoring listings archived by administrators,
--      while preserving historical order/review visibility and admin restore.
--   2. Archived seller shop lock in protect_product_fields() prevents owners of
--      archived shops (seller_shops.is_archived = TRUE) from inserting, editing,
--      or restoring products while still allowing stock restoration RPCs and
--      verified review rating aggregate synchronization.
--   3. Singleton & fail-closed guarantee on sarvex_internal.marketplace_runtime_controls
--      (never enables marketplace_writes_enabled).
--   4. Database-enforced write-freeze & active-shop Storage guard policies on
--      storage.objects when the migration role manages Storage (with explicit
--      SKIPPED_STORAGE_FREEZE_POLICY warning if managed by supabase_storage_admin).
-- ============================================================================

BEGIN;

-- ============================================================================
-- 1. FAIL-CLOSED PREFLIGHT VERIFICATION OF V4.1 BASELINE
-- ============================================================================
DO $$
DECLARE
  v_postgres_oid OID;
  v_schema_oid OID;
  v_missing_objs TEXT := '';
BEGIN
  SELECT oid INTO v_postgres_oid
  FROM pg_catalog.pg_roles
  WHERE rolname = 'postgres';

  IF v_postgres_oid IS NULL THEN
    RAISE EXCEPTION 'V4.1.1 PREFLIGHT FAIL: Required owning role "postgres" does not exist.'
      USING ERRCODE = '42704';
  END IF;

  SELECT oid INTO v_schema_oid
  FROM pg_catalog.pg_namespace
  WHERE nspname = 'sarvex_internal';

  IF v_schema_oid IS NULL THEN
    RAISE EXCEPTION 'V4.1.1 PREFLIGHT FAIL: Schema sarvex_internal missing. Apply V4 and V4.1 first.'
      USING ERRCODE = '3F000';
  END IF;

  REVOKE ALL ON SCHEMA sarvex_internal FROM PUBLIC, anon, authenticated, service_role;

  IF to_regclass('sarvex_internal.marketplace_runtime_controls') IS NULL THEN
    v_missing_objs := v_missing_objs || 'sarvex_internal.marketplace_runtime_controls, ';
  END IF;
  IF to_regclass('sarvex_internal.maintenance_context') IS NULL THEN
    v_missing_objs := v_missing_objs || 'sarvex_internal.maintenance_context, ';
  END IF;
  IF to_regclass('sarvex_internal.order_rpc_context') IS NULL THEN
    v_missing_objs := v_missing_objs || 'sarvex_internal.order_rpc_context, ';
  END IF;
  IF v_missing_objs <> '' THEN
    RAISE EXCEPTION 'V4.1.1 PREFLIGHT FAIL: V4.1 internal objects missing: %.', rtrim(v_missing_objs, ', ')
      USING ERRCODE = '42P01';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_attribute
    WHERE attrelid = 'public.products'::regclass
      AND attname = 'is_archived'
      AND NOT attisdropped
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_attribute
    WHERE attrelid = 'public.seller_shops'::regclass
      AND attname = 'is_archived'
      AND NOT attisdropped
  ) THEN
    RAISE EXCEPTION 'V4.1.1 PREFLIGHT FAIL: V4.1 soft-archive columns missing on products or seller_shops.'
      USING ERRCODE = '42703';
  END IF;
END $$;

-- Guarantee singleton row on sarvex_internal.marketplace_runtime_controls without changing existing TRUE/FALSE state
INSERT INTO sarvex_internal.marketplace_runtime_controls (id, marketplace_writes_enabled, updated_at, updated_reason)
VALUES (1, FALSE, NOW(), 'V4.1.1 fail-closed default write freeze check')
ON CONFLICT (id) DO NOTHING;

-- ============================================================================
-- 2. ADMIN PRODUCT ARCHIVAL FLAG & IDEMPOTENT BACKFILL
-- ============================================================================
ALTER TABLE IF EXISTS public.products
  ADD COLUMN IF NOT EXISTS archived_by_admin BOOLEAN NOT NULL DEFAULT FALSE;

DO $$
BEGIN
  INSERT INTO sarvex_internal.maintenance_context (
    txid, backend_pid, operation, target_table, target_id
  ) VALUES (
    txid_current(), pg_backend_pid(), 'v4_1_migration_backfill', 'products', NULL
  );

  UPDATE public.products p
  SET archived_by_admin = TRUE
  WHERE COALESCE(p.is_archived, FALSE) = TRUE
    AND COALESCE(p.archived_by_admin, FALSE) = FALSE
    AND EXISTS (
      SELECT 1
      FROM public.admin_audit_logs l
      WHERE l.target_table = 'products'
        AND l.target_id = p.id::text
        AND l.action = 'product_archived'
        AND l.created_at = (
          SELECT MAX(l2.created_at)
          FROM public.admin_audit_logs l2
          WHERE l2.target_table = 'products'
            AND l2.target_id = p.id::text
            AND l2.action IN ('product_archived', 'product_unarchived')
        )
    );

  DELETE FROM sarvex_internal.maintenance_context
  WHERE txid = txid_current()
    AND backend_pid = pg_backend_pid()
    AND operation = 'v4_1_migration_backfill';
EXCEPTION WHEN OTHERS THEN
  DELETE FROM sarvex_internal.maintenance_context
  WHERE txid = txid_current()
    AND backend_pid = pg_backend_pid()
    AND operation = 'v4_1_migration_backfill';
  RAISE;
END $$;

-- ============================================================================
-- 3. HARDENED protect_product_fields() TRIGGER FUNCTION
--    - Blocks archived shop owners from INSERT / UPDATE / restore on products
--    - Prevents sellers from unarchiving admin-archived products
--    - Preserves RPC stock deductions/restorations & verified review rating sync
-- ============================================================================
CREATE OR REPLACE FUNCTION public.protect_product_fields()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
DECLARE
  v_ctx TEXT;
  v_is_admin BOOLEAN := FALSE;
  v_ctx_id UUID;
  v_ctx_op TEXT;
  v_ctx_order_id UUID;
  v_ctx_item_id UUID;
  v_ctx_delta INTEGER;
  v_shop_owner UUID;
  v_shop_status TEXT;
  v_has_active_shop BOOLEAN := FALSE;
BEGIN
  v_ctx := sarvex_internal.resolve_caller_context();
  v_is_admin := (v_ctx IN ('DBA_DIRECT', 'ADMIN_HUMAN'));

  IF v_ctx IN ('SERVICE_ROLE', 'ANON', 'INVALID_CONTEXT') THEN
    RAISE EXCEPTION 'Security Exception: Caller context "%" is not permitted to mutate products.', v_ctx
      USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NOT v_is_admin THEN
      NEW.rating := 0.0;
      NEW.rating_count := 0;
      NEW.is_featured := FALSE;
      NEW.badge := NULL;
      NEW.is_archived := FALSE;
      NEW.archived_by_admin := FALSE;
      NEW.archived_at := NULL;
      NEW.created_at := NOW();
      NEW.updated_at := NOW();

      SELECT EXISTS (
        SELECT 1
        FROM public.seller_shops s
        WHERE s.id = NEW.seller_shop_id
          AND s.owner_id = auth.uid()
          AND s.approval_status = 'approved'
          AND COALESCE(s.is_archived, FALSE) = FALSE
      ) INTO v_has_active_shop;

      IF NOT COALESCE(v_has_active_shop, FALSE) THEN
        RAISE EXCEPTION 'Security Exception: Cannot create products for a shop you do not own, an unapproved shop, or an archived shop.'
          USING ERRCODE = '42501';
      END IF;
    ELSE
      NEW.is_archived := COALESCE(NEW.is_archived, FALSE);
      IF NEW.is_archived THEN
        NEW.archived_by_admin := COALESCE(NEW.archived_by_admin, TRUE);
        NEW.archived_at := COALESCE(NEW.archived_at, NOW());
      ELSE
        NEW.archived_by_admin := FALSE;
        NEW.archived_at := NULL;
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  -- TG_OP = 'UPDATE'
  -- Verify stock_quantity RPC delta FIRST so cancellations/checkout work consistently
  -- even if the seller shop is later archived.
  IF (to_jsonb(NEW) - 'stock_quantity' - 'updated_at') IS NOT DISTINCT FROM (to_jsonb(OLD) - 'stock_quantity' - 'updated_at')
     AND NEW.stock_quantity IS DISTINCT FROM OLD.stock_quantity THEN
    SELECT id, operation, order_id, order_item_id, expected_stock_delta
    INTO v_ctx_id, v_ctx_op, v_ctx_order_id, v_ctx_item_id, v_ctx_delta
    FROM sarvex_internal.order_rpc_context
    WHERE txid = txid_current()
      AND backend_pid = pg_backend_pid()
      AND operation IN ('place_order', 'cancel_order_stock')
      AND product_id = OLD.id
    LIMIT 1;

    IF v_ctx_id IS NOT NULL THEN
      IF NEW.stock_quantity IS NULL OR NEW.stock_quantity < 0 THEN
        RAISE EXCEPTION 'Security Exception: Product stock_quantity cannot be NULL or negative.'
          USING ERRCODE = '23514';
      END IF;
      IF (NEW.stock_quantity - COALESCE(OLD.stock_quantity, 0)) IS DISTINCT FROM v_ctx_delta THEN
        RAISE EXCEPTION 'Security Exception: Product stock_quantity change does not match authorized order delta.'
          USING ERRCODE = '42501';
      END IF;

      IF v_ctx_op = 'place_order' THEN
        IF OLD.stock_quantity IS NULL OR v_ctx_delta >= 0 OR NOT EXISTS (
          SELECT 1
          FROM public.order_items oi
          JOIN public.orders o ON o.id = oi.order_id
          WHERE oi.id = v_ctx_item_id
            AND oi.order_id = v_ctx_order_id
            AND oi.product_id = OLD.id
            AND oi.quantity = (-v_ctx_delta)
            AND oi.item_status = 'placed'
            AND (o.customer_id = auth.uid() OR v_is_admin)
        ) THEN
          RAISE EXCEPTION 'Security Exception: Checkout stock deduction failed relational order verification.'
            USING ERRCODE = '42501';
        END IF;
      ELSIF v_ctx_op = 'cancel_order_stock' THEN
        SELECT s.owner_id, s.approval_status
        INTO v_shop_owner, v_shop_status
        FROM public.order_items oi
        JOIN public.seller_shops s ON s.id = oi.seller_shop_id
        WHERE oi.id = v_ctx_item_id;

        IF v_ctx_delta <= 0 OR NOT EXISTS (
          SELECT 1
          FROM public.order_items oi
          JOIN public.orders o ON o.id = oi.order_id
          WHERE oi.id = v_ctx_item_id
            AND oi.order_id = v_ctx_order_id
            AND oi.product_id = OLD.id
            AND oi.quantity = v_ctx_delta
            AND oi.item_status <> 'cancelled'
            AND o.financial_reconciliation_status = 'reconciled'
            AND (
              (v_is_admin AND oi.item_status <> 'delivered')
              OR (
                auth.uid() IS NOT NULL
                AND o.customer_id = auth.uid()
                AND oi.item_status IN ('placed', 'confirmed')
              )
              OR (
                auth.uid() IS NOT NULL
                AND v_shop_owner = auth.uid()
                AND v_shop_status = 'approved'
                AND oi.item_status IN ('placed', 'confirmed')
              )
            )
        ) THEN
          RAISE EXCEPTION 'Security Exception: Cancellation stock restoration failed relational order verification.'
            USING ERRCODE = '42501';
        END IF;
      END IF;

      NEW.updated_at := NOW();
      RETURN NEW;
    END IF;
  END IF;

  NEW.is_archived := COALESCE(NEW.is_archived, FALSE);
  IF NEW.is_archived IS DISTINCT FROM COALESCE(OLD.is_archived, FALSE) THEN
    NEW.archived_at := CASE WHEN NEW.is_archived THEN COALESCE(NEW.archived_at, NOW()) ELSE NULL END;
  ELSIF NOT NEW.is_archived THEN
    NEW.archived_at := NULL;
  END IF;

  IF v_is_admin THEN
    NEW.id := OLD.id;
    NEW.created_at := OLD.created_at;

    IF NOT NEW.is_archived THEN
      NEW.archived_by_admin := FALSE;
    ELSIF COALESCE(OLD.is_archived, FALSE) = FALSE AND NEW.is_archived = TRUE THEN
      NEW.archived_by_admin := TRUE;
    ELSE
      NEW.archived_by_admin := COALESCE(NEW.archived_by_admin, OLD.archived_by_admin, FALSE);
    END IF;

    NEW.updated_at := NOW();
    RETURN NEW;
  END IF;

  NEW.id := OLD.id;
  NEW.created_at := OLD.created_at;

  -- Synchronize verified review rating aggregates cleanly even on products of archived shops
  IF NEW.rating IS DISTINCT FROM OLD.rating OR NEW.rating_count IS DISTINCT FROM OLD.rating_count THEN
    DECLARE
      v_auth_avg NUMERIC;
      v_auth_count INTEGER;
    BEGIN
      SELECT COALESCE(ROUND(AVG(rating)::numeric, 1), 0.0), COUNT(*)::integer
      INTO v_auth_avg, v_auth_count
      FROM public.reviews
      WHERE product_id = OLD.id;

      IF NEW.rating = v_auth_avg AND NEW.rating_count = v_auth_count THEN
        NULL;
      ELSE
        RAISE EXCEPTION 'Security Exception: Product rating and rating_count can only be updated to match verified review aggregates.'
          USING ERRCODE = '42501';
      END IF;
    END;
  END IF;

  IF (to_jsonb(NEW) - 'rating' - 'rating_count' - 'updated_at') IS DISTINCT FROM (to_jsonb(OLD) - 'rating' - 'rating_count' - 'updated_at') THEN
    IF NOT public.is_seller_shop_owner(OLD.seller_shop_id) THEN
      RAISE EXCEPTION 'Security Exception: Cannot modify products belonging to another seller.'
        USING ERRCODE = '42501';
    END IF;

    SELECT EXISTS (
      SELECT 1
      FROM public.seller_shops s
      WHERE s.id = OLD.seller_shop_id
        AND s.owner_id = auth.uid()
        AND s.approval_status = 'approved'
        AND COALESCE(s.is_archived, FALSE) = FALSE
    ) INTO v_has_active_shop;

    IF NOT COALESCE(v_has_active_shop, FALSE) THEN
      RAISE EXCEPTION 'Security Exception: Archived seller shops cannot edit or restore product listings.'
        USING ERRCODE = '42501';
    END IF;

    IF NEW.seller_shop_id IS DISTINCT FROM OLD.seller_shop_id THEN
      RAISE EXCEPTION 'Security Exception: Product shop assignment cannot be altered.'
        USING ERRCODE = '42501';
    END IF;
    IF NEW.is_featured IS DISTINCT FROM OLD.is_featured THEN
      RAISE EXCEPTION 'Security Exception: Only SARVEX administrators can designate featured products.'
        USING ERRCODE = '42501';
    END IF;
    IF NEW.badge IS DISTINCT FROM OLD.badge THEN
      RAISE EXCEPTION 'Security Exception: Only SARVEX administrators can alter product assurance badges.'
        USING ERRCODE = '42501';
    END IF;
    IF NEW.archived_by_admin IS DISTINCT FROM OLD.archived_by_admin THEN
      RAISE EXCEPTION 'Security Exception: Only SARVEX administrators can alter admin archival flags.'
        USING ERRCODE = '42501';
    END IF;
    IF COALESCE(OLD.is_archived, FALSE) = TRUE
       AND COALESCE(NEW.is_archived, FALSE) = FALSE
       AND COALESCE(OLD.archived_by_admin, FALSE) = TRUE THEN
      RAISE EXCEPTION 'Security Exception: Only SARVEX administrators can restore a product archived by an administrator.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  NEW.updated_at := NOW();
  RETURN NEW;
END;
$$;

ALTER FUNCTION public.protect_product_fields() OWNER TO postgres;

-- ============================================================================
-- 4. STORAGE WRITE-FREEZE & ACTIVE-SHOP UPLOAD GUARD (WHEN MANAGED BY CALLER)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.can_write_marketplace_storage_object(p_bucket_id TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
DECLARE
  v_ctx TEXT;
BEGIN
  IF NOT sarvex_internal.is_marketplace_writes_enabled() THEN
    RETURN FALSE;
  END IF;

  v_ctx := sarvex_internal.resolve_caller_context();
  IF v_ctx IN ('SERVICE_ROLE', 'ANON', 'INVALID_CONTEXT', 'AUTH_ADMIN') THEN
    RETURN FALSE;
  END IF;

  IF v_ctx IN ('DBA_DIRECT', 'ADMIN_HUMAN') THEN
    RETURN TRUE;
  END IF;

  IF p_bucket_id = 'product-images' THEN
    RETURN auth.uid() IS NOT NULL AND EXISTS (
      SELECT 1
      FROM public.seller_shops s
      WHERE s.owner_id = auth.uid()
        AND s.approval_status = 'approved'
        AND COALESCE(s.is_archived, FALSE) = FALSE
    );
  END IF;

  RETURN auth.uid() IS NOT NULL;
END;
$$;

ALTER FUNCTION public.can_write_marketplace_storage_object(TEXT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.can_write_marketplace_storage_object(TEXT) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.can_write_marketplace_storage_object(TEXT) TO authenticated;

DO $$
DECLARE
  v_storage_objects_exists BOOLEAN := FALSE;
  v_can_manage_storage BOOLEAN := FALSE;
  v_storage_owner TEXT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname = 'storage') THEN
    RAISE WARNING 'SKIPPED_STORAGE_FREEZE_POLICY: schema "storage" does not exist.';
    RETURN;
  END IF;

  SELECT
    TRUE,
    (
      pg_catalog.pg_get_userbyid(c.relowner) = current_user
      OR pg_catalog.pg_has_role(current_user, c.relowner, 'MEMBER')
      OR EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = current_user AND rolsuper)
    ),
    pg_catalog.pg_get_userbyid(c.relowner)
  INTO v_storage_objects_exists, v_can_manage_storage, v_storage_owner
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'storage'
    AND c.relname = 'objects';

  IF NOT COALESCE(v_storage_objects_exists, FALSE) THEN
    RAISE WARNING 'SKIPPED_STORAGE_FREEZE_POLICY: table storage.objects does not exist.';
    RETURN;
  END IF;

  IF COALESCE(v_can_manage_storage, FALSE) THEN
    DROP POLICY IF EXISTS "SARVEX write freeze and active shop guard (INSERT)" ON storage.objects;
    CREATE POLICY "SARVEX write freeze and active shop guard (INSERT)"
      ON storage.objects AS RESTRICTIVE FOR INSERT TO authenticated
      WITH CHECK (public.can_write_marketplace_storage_object(bucket_id));

    DROP POLICY IF EXISTS "SARVEX write freeze and active shop guard (UPDATE)" ON storage.objects;
    CREATE POLICY "SARVEX write freeze and active shop guard (UPDATE)"
      ON storage.objects AS RESTRICTIVE FOR UPDATE TO authenticated
      USING (public.can_write_marketplace_storage_object(bucket_id))
      WITH CHECK (public.can_write_marketplace_storage_object(bucket_id));

    DROP POLICY IF EXISTS "SARVEX write freeze and active shop guard (DELETE)" ON storage.objects;
    CREATE POLICY "SARVEX write freeze and active shop guard (DELETE)"
      ON storage.objects AS RESTRICTIVE FOR DELETE TO authenticated
      USING (public.can_write_marketplace_storage_object(bucket_id));
  ELSE
    RAISE WARNING 'SKIPPED_STORAGE_FREEZE_POLICY: storage.objects is owned by "%" (current role "%"); configure write-freeze storage RLS or rely on fail-closed client/API controls.',
      COALESCE(v_storage_owner, 'unknown'), current_user;
  END IF;
END $$;

COMMIT;
