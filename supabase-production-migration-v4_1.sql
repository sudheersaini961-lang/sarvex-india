-- ============================================================================
-- SARVEX INDIA: FORWARD-ONLY SECURITY & INTEGRITY MIGRATION (V4.1)
-- Applies cleanly and idempotently on top of V4 (supabase-production-migration.sql)
-- without modifying V4 or authentic V3 baseline files.
--
-- Financial Policy: OPTION A (IMMUTABLE ORIGINAL ORDER TOTAL)
--   - orders.total_amount: immutable original placed order total
--   - orders.active_total_amount: live sum of non-cancelled items (COD amount due)
--   - orders.cancelled_amount: live sum of cancelled items
--   - orders.financial_reconciliation_status: 'reconciled' | 'quarantined_legacy_mismatch'
--
-- Fail-Closed Default:
--   - sarvex_internal.marketplace_runtime_controls starts with
--     marketplace_writes_enabled = FALSE. This migration NEVER enables writes.
--
-- Trust Boundary Note:
--   - PostgreSQL evaluates request.jwt.claim.role / request.jwt.claims GUCs and
--     active database execution roles; PostgreSQL SQL does NOT cryptographically
--     verify JWT signatures (PostgREST validates JWTs at the API gateway).
-- ============================================================================

BEGIN;

-- ============================================================================
-- 1. FAIL-CLOSED PREFLIGHT VERIFICATION OF V4 BASELINE & INTERNAL SCHEMA
-- ============================================================================
DO $$
DECLARE
  v_postgres_oid OID;
  v_schema_oid OID;
  v_schema_owner_oid OID;
  v_bad_grantees TEXT;
  v_tbl_oid OID;
  v_missing_tables TEXT;
BEGIN
  SELECT oid INTO v_postgres_oid
  FROM pg_catalog.pg_roles
  WHERE rolname = 'postgres';

  IF v_postgres_oid IS NULL THEN
    RAISE EXCEPTION 'V4.1 PREFLIGHT FAIL: Required owning role "postgres" does not exist.'
      USING ERRCODE = '42704';
  END IF;

  SELECT n.oid, n.nspowner
  INTO v_schema_oid, v_schema_owner_oid
  FROM pg_catalog.pg_namespace n
  WHERE n.nspname = 'sarvex_internal';

  IF v_schema_oid IS NULL THEN
    RAISE EXCEPTION 'V4.1 PREFLIGHT FAIL: Schema sarvex_internal missing. Apply V4 migration first.'
      USING ERRCODE = '3F000';
  END IF;

  IF v_schema_owner_oid IS DISTINCT FROM v_postgres_oid THEN
    RAISE EXCEPTION 'V4.1 PREFLIGHT FAIL: Schema sarvex_internal must be owned by postgres.'
      USING ERRCODE = '42501';
  END IF;

  REVOKE ALL ON SCHEMA sarvex_internal FROM PUBLIC, anon, authenticated, service_role;

  SELECT string_agg(t.tbl, ', ')
  INTO v_missing_tables
  FROM unnest(ARRAY[
    'customer_profiles', 'seller_shops', 'products', 'cart_items',
    'orders', 'order_items', 'order_idempotency_keys', 'reviews',
    'review_helpful_votes', 'wishlist_items', 'categories', 'customer_addresses',
    'banners', 'seller_payouts', 'sarvex_admin_allowlist', 'admin_audit_logs'
  ]) AS t(tbl)
  WHERE to_regclass('public.' || t.tbl) IS NULL;

  IF v_missing_tables IS NOT NULL THEN
    RAISE EXCEPTION 'V4.1 PREFLIGHT FAIL: Required V4 public tables missing: %.', v_missing_tables
      USING ERRCODE = '42P01';
  END IF;

  v_tbl_oid := to_regclass('sarvex_internal.order_rpc_context');
  IF v_tbl_oid IS NULL THEN
    RAISE EXCEPTION 'V4.1 PREFLIGHT FAIL: sarvex_internal.order_rpc_context missing.'
      USING ERRCODE = '42P01';
  END IF;
END $$;

-- ============================================================================
-- 2. INTERNAL RUNTIME CONTROLS, MAINTENANCE CONTEXT & RPC CONTEXT HARDENING
-- ============================================================================
CREATE TABLE IF NOT EXISTS sarvex_internal.marketplace_runtime_controls (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  marketplace_writes_enabled BOOLEAN NOT NULL DEFAULT FALSE,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_reason TEXT
);

ALTER TABLE sarvex_internal.marketplace_runtime_controls OWNER TO postgres;
REVOKE ALL ON TABLE sarvex_internal.marketplace_runtime_controls FROM PUBLIC, anon, authenticated, service_role;
ALTER TABLE sarvex_internal.marketplace_runtime_controls ENABLE ROW LEVEL SECURITY;
ALTER TABLE sarvex_internal.marketplace_runtime_controls FORCE ROW LEVEL SECURITY;

-- Seed singleton row ONLY if missing; never flips TRUE to FALSE or FALSE to TRUE automatically on re-runs
INSERT INTO sarvex_internal.marketplace_runtime_controls (id, marketplace_writes_enabled, updated_at, updated_reason)
VALUES (1, FALSE, NOW(), 'V4.1 fail-closed default write freeze')
ON CONFLICT (id) DO NOTHING;

CREATE TABLE IF NOT EXISTS sarvex_internal.maintenance_context (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  txid BIGINT NOT NULL,
  backend_pid INTEGER NOT NULL,
  operation TEXT NOT NULL CHECK (operation IN ('reconcile_quarantined_order', 'bootstrap_first_admin', 'v4_1_migration_backfill')),
  target_table TEXT,
  target_id UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE sarvex_internal.maintenance_context OWNER TO postgres;
REVOKE ALL ON TABLE sarvex_internal.maintenance_context FROM PUBLIC, anon, authenticated, service_role;
ALTER TABLE sarvex_internal.maintenance_context ENABLE ROW LEVEL SECURITY;
ALTER TABLE sarvex_internal.maintenance_context FORCE ROW LEVEL SECURITY;

-- Extend sarvex_internal.order_rpc_context CHECK constraint idempotently and audit catalog safety
DO $$
DECLARE
  v_schema_oid OID;
  v_tbl_oid OID;
  v_postgres_oid OID;
  v_att_op SMALLINT;
  v_con RECORD;
  v_extracted_ops TEXT[];
  v_target_ops TEXT[] := ARRAY['cancel_order_item', 'cancel_order_stock', 'place_order', 'recalculate_order_totals', 'update_item_status'];
  v_has_match BOOLEAN := FALSE;
  v_bad_grantees TEXT;
  v_bad_triggers TEXT;
  v_bad_rules TEXT;
  v_bad_inherits TEXT;
  v_pol_count INTEGER;
  v_col_count INTEGER;
BEGIN
  SELECT oid INTO v_postgres_oid FROM pg_catalog.pg_roles WHERE rolname = 'postgres';
  SELECT oid INTO v_schema_oid FROM pg_catalog.pg_namespace WHERE nspname = 'sarvex_internal';
  v_tbl_oid := to_regclass('sarvex_internal.order_rpc_context');

  FOR v_con IN
    SELECT c.conname, pg_catalog.pg_get_constraintdef(c.oid) AS cdef
    FROM pg_catalog.pg_constraint c
    JOIN pg_catalog.pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
    WHERE c.conrelid = v_tbl_oid
      AND c.contype = 'c'
      AND a.attname = 'operation'
  LOOP
    SELECT array_agg(DISTINCT val ORDER BY val) INTO v_extracted_ops
    FROM (SELECT (regexp_matches(v_con.cdef, '''([^'']*)''', 'g'))[1] AS val) s;

    IF v_extracted_ops = v_target_ops
       AND v_con.cdef !~* '\m(OR|NOT|IS\s+NULL|LIKE|BETWEEN)\M' THEN
      v_has_match := TRUE;
    ELSE
      EXECUTE format('ALTER TABLE sarvex_internal.order_rpc_context DROP CONSTRAINT %I', v_con.conname);
    END IF;
  END LOOP;

  IF NOT v_has_match THEN
    ALTER TABLE sarvex_internal.order_rpc_context
      ADD CONSTRAINT order_rpc_context_operation_check
      CHECK (operation IN ('place_order', 'cancel_order_stock', 'cancel_order_item', 'update_item_status', 'recalculate_order_totals'));
  END IF;

  -- Clean any stale/aborted rows if needed (current tx only unaffected) and re-audit catalog security on all 3 internal tables
  FOR v_tbl_oid IN
    SELECT c.oid
    FROM pg_catalog.pg_class c
    WHERE c.relnamespace = v_schema_oid
      AND c.relname IN ('order_rpc_context', 'marketplace_runtime_controls', 'maintenance_context')
  LOOP
    IF EXISTS (
      SELECT 1 FROM pg_catalog.pg_class c
      WHERE c.oid = v_tbl_oid
        AND (c.relowner IS DISTINCT FROM v_postgres_oid OR NOT c.relrowsecurity OR NOT c.relforcerowsecurity OR c.relkind <> 'r' OR c.relpersistence <> 'p' OR c.relispartition)
    ) THEN
      RAISE EXCEPTION 'Security Violation: Internal table OID % failed ownership/FORCE RLS check.', v_tbl_oid USING ERRCODE = '42501';
    END IF;

    SELECT count(*) INTO v_pol_count FROM pg_catalog.pg_policy WHERE polrelid = v_tbl_oid;
    IF v_pol_count > 0 THEN
      RAISE EXCEPTION 'Security Violation: Internal table OID % contains unexpected RLS policies.', v_tbl_oid USING ERRCODE = '42501';
    END IF;

    SELECT string_agg(t.tgname, ', ') INTO v_bad_triggers FROM pg_catalog.pg_trigger t WHERE t.tgrelid = v_tbl_oid AND NOT t.tgisinternal;
    SELECT string_agg(rw.rulename, ', ') INTO v_bad_rules FROM pg_catalog.pg_rewrite rw WHERE rw.ev_class = v_tbl_oid;
    SELECT string_agg(i.inhrelid::regclass::text, ', ') INTO v_bad_inherits FROM pg_catalog.pg_inherits i WHERE i.inhrelid = v_tbl_oid OR i.inhparent = v_tbl_oid;
    IF v_bad_triggers IS NOT NULL OR v_bad_rules IS NOT NULL OR v_bad_inherits IS NOT NULL THEN
      RAISE EXCEPTION 'Security Violation: Internal table OID % has unexpected triggers/rules/inheritance.', v_tbl_oid USING ERRCODE = '42501';
    END IF;

    SELECT string_agg(DISTINCT CASE WHEN x.grantee = 0 THEN 'PUBLIC' ELSE pg_catalog.pg_get_userbyid(x.grantee) END, ', ')
    INTO v_bad_grantees
    FROM pg_catalog.pg_class c
    CROSS JOIN LATERAL pg_catalog.aclexplode(COALESCE(c.relacl, pg_catalog.acldefault('r', c.relowner))) x
    WHERE c.oid = v_tbl_oid AND (x.grantee = 0 OR x.grantee <> v_postgres_oid);

    IF v_bad_grantees IS NOT NULL THEN
      RAISE EXCEPTION 'Security Violation: Internal table OID % retains non-postgres ACLs: %.', v_tbl_oid, v_bad_grantees USING ERRCODE = '42501';
    END IF;
  END LOOP;

  SELECT count(*) INTO v_col_count
  FROM pg_catalog.pg_attribute a
  WHERE a.attrelid = 'sarvex_internal.order_rpc_context'::regclass AND a.attnum > 0 AND NOT a.attisdropped;
  IF v_col_count <> 9 THEN
    RAISE EXCEPTION 'Catalog Mismatch: sarvex_internal.order_rpc_context column count expected 9, got %.', v_col_count USING ERRCODE = '42804';
  END IF;
END $$;

-- ============================================================================
-- 3. CALLER CONTEXT RESOLUTION, ADMIN VERIFICATION (EXCLUDING service_role)
--    AND GLOBAL WRITE-FREEZE INFRASTRUCTURE
-- ============================================================================

-- NOTE: PostgreSQL SQL evaluates active DB roles + PostgREST JWT GUCs only;
-- cryptographic JWT signature verification is performed upstream by PostgREST.
CREATE OR REPLACE FUNCTION sarvex_internal.resolve_caller_context()
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
DECLARE
  v_pg_role TEXT;
  v_claim_role TEXT;
  v_claims_raw TEXT;
  v_claims_role TEXT;
  v_jwt_role TEXT;
  v_claim_sub TEXT;
  v_uid UUID;
  v_email TEXT;
  v_confirmed TIMESTAMPTZ;
  v_is_allowlisted BOOLEAN := FALSE;
BEGIN
  v_pg_role := COALESCE(NULLIF(current_setting('role', true), 'none'), session_user::text);

  BEGIN
    v_claim_role := NULLIF(current_setting('request.jwt.claim.role', true), '');
  EXCEPTION WHEN OTHERS THEN
    RETURN 'INVALID_CONTEXT';
  END;

  BEGIN
    v_claims_raw := NULLIF(current_setting('request.jwt.claims', true), '');
    IF v_claims_raw IS NOT NULL THEN
      v_claims_role := NULLIF((v_claims_raw::jsonb ->> 'role'), '');
    END IF;
  EXCEPTION WHEN OTHERS THEN
    RETURN 'INVALID_CONTEXT';
  END;

  -- Reject conflicting JWT role GUCs
  IF v_claim_role IS NOT NULL AND v_claims_role IS NOT NULL AND v_claim_role IS DISTINCT FROM v_claims_role THEN
    RETURN 'INVALID_CONTEXT';
  END IF;

  v_jwt_role := COALESCE(v_claim_role, v_claims_role);
  v_claim_sub := NULLIF(current_setting('request.jwt.claim.sub', true), '');

  -- 1. Direct psql / CLI / migration admin connection (outside PostgREST JWT context)
  IF session_user IN ('postgres', 'supabase_admin')
     AND v_pg_role IN ('postgres', 'supabase_admin')
     AND v_jwt_role IS NULL
     AND v_claim_sub IS NULL
     AND v_claims_raw IS NULL THEN
    RETURN 'DBA_DIRECT';
  END IF;

  -- 2. GoTrue auth signup role (non-admin; strictly limited to customer_profiles signup INSERT when writes enabled)
  IF v_pg_role = 'supabase_auth_admin' AND v_jwt_role IS NULL THEN
    RETURN 'AUTH_ADMIN';
  END IF;

  -- 3. Supabase service_role (NEVER considered an admin for marketplace operations)
  IF v_pg_role = 'service_role'
     AND (v_jwt_role IS NULL OR v_jwt_role = 'service_role') THEN
    RETURN 'SERVICE_ROLE';
  END IF;

  -- 4. PostgREST anonymous caller
  IF v_pg_role = 'anon'
     AND (v_jwt_role IS NULL OR v_jwt_role = 'anon') THEN
    RETURN 'ANON';
  END IF;

  -- 5. PostgREST authenticated caller -> distinguish verified allowlisted human admin vs regular authenticated user
  IF v_pg_role = 'authenticated' AND v_jwt_role = 'authenticated' THEN
    v_uid := auth.uid();
    IF v_uid IS NULL THEN
      RETURN 'INVALID_CONTEXT';
    END IF;

    SELECT u.email, u.email_confirmed_at
    INTO v_email, v_confirmed
    FROM auth.users u
    WHERE u.id = v_uid
      AND u.deleted_at IS NULL;

    IF v_email IS NOT NULL AND v_confirmed IS NOT NULL THEN
      SELECT EXISTS (
        SELECT 1
        FROM public.sarvex_admin_allowlist a
        WHERE a.user_id = v_uid
          AND lower(trim(a.email)) = lower(trim(v_email))
      ) INTO v_is_allowlisted;

      IF COALESCE(v_is_allowlisted, FALSE) THEN
        RETURN 'ADMIN_HUMAN';
      END IF;
    END IF;

    RETURN 'AUTHENTICATED';
  END IF;

  RETURN 'INVALID_CONTEXT';
END;
$$;

ALTER FUNCTION sarvex_internal.resolve_caller_context() OWNER TO postgres;
REVOKE ALL ON FUNCTION sarvex_internal.resolve_caller_context() FROM PUBLIC, anon, authenticated, service_role;

-- Update public.is_sarvex_admin() so service_role ALWAYS returns FALSE.
-- Only DBA_DIRECT and allowlisted verified ADMIN_HUMAN return TRUE.
CREATE OR REPLACE FUNCTION public.is_sarvex_admin()
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
  SELECT sarvex_internal.resolve_caller_context() IN ('DBA_DIRECT', 'ADMIN_HUMAN');
$$;

ALTER FUNCTION public.is_sarvex_admin() OWNER TO postgres;

-- Global write-freeze reader helper (internal + read-only public status RPC)
CREATE OR REPLACE FUNCTION sarvex_internal.is_marketplace_writes_enabled()
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, sarvex_internal, pg_temp
AS $$
  SELECT COALESCE(
    (SELECT c.marketplace_writes_enabled
     FROM sarvex_internal.marketplace_runtime_controls c
     WHERE c.id = 1),
    FALSE
  );
$$;

ALTER FUNCTION sarvex_internal.is_marketplace_writes_enabled() OWNER TO postgres;
REVOKE ALL ON FUNCTION sarvex_internal.is_marketplace_writes_enabled() FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_marketplace_runtime_status()
RETURNS JSONB
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, sarvex_internal, pg_temp
AS $$
  SELECT jsonb_build_object(
    'marketplace_writes_enabled', sarvex_internal.is_marketplace_writes_enabled()
  );
$$;

ALTER FUNCTION public.get_marketplace_runtime_status() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_marketplace_runtime_status() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_marketplace_runtime_status() TO anon, authenticated, service_role;

-- First-firing BEFORE trigger (alphabetical name trg_00_enforce_marketplace_write_freeze)
-- Enforces BOTH the global fail-closed write freeze AND strict service_role/DBA_DIRECT boundaries.
CREATE OR REPLACE FUNCTION sarvex_internal.trg_00_enforce_marketplace_write_freeze()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
DECLARE
  v_ctx TEXT;
  v_writes_enabled BOOLEAN;
  v_row_id UUID;
  v_has_maint BOOLEAN := FALSE;
  v_has_bootstrap_maint BOOLEAN := FALSE;
BEGIN
  v_ctx := sarvex_internal.resolve_caller_context();
  v_writes_enabled := sarvex_internal.is_marketplace_writes_enabled();

  IF v_ctx = 'INVALID_CONTEXT' THEN
    RAISE EXCEPTION 'Security Exception: Invalid or mismatched caller execution context.'
      USING ERRCODE = '42501';
  END IF;

  -- Identify row UUID cleanly when table uses UUID id (categories uses TEXT id)
  IF TG_TABLE_NAME <> 'categories' THEN
    v_row_id := COALESCE(
      NULLIF(to_jsonb(NEW) ->> 'id', '')::uuid,
      NULLIF(to_jsonb(OLD) ->> 'id', '')::uuid
    );
  END IF;

  -- Check active DBA/bootstrap maintenance context strictly bound to txid + pid + operation
  SELECT EXISTS (
    SELECT 1
    FROM sarvex_internal.maintenance_context mc
    WHERE mc.txid = txid_current()
      AND mc.backend_pid = pg_backend_pid()
      AND (mc.target_table IS NULL OR mc.target_table = TG_TABLE_NAME)
      AND (mc.target_id IS NULL OR mc.target_id = v_row_id)
  ) INTO v_has_maint;

  SELECT EXISTS (
    SELECT 1
    FROM sarvex_internal.maintenance_context mc
    WHERE mc.txid = txid_current()
      AND mc.backend_pid = pg_backend_pid()
      AND mc.operation = 'bootstrap_first_admin'
      AND mc.target_table = 'customer_profiles'
  ) INTO v_has_bootstrap_maint;

  -- Hard service_role boundary even when marketplace writes are enabled:
  -- service_role may ONLY upsert customer_profiles inside bootstrap_first_admin*
  IF v_ctx = 'SERVICE_ROLE' THEN
    IF TG_TABLE_NAME = 'customer_profiles' AND v_has_bootstrap_maint AND TG_OP IN ('INSERT', 'UPDATE') THEN
      RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
    END IF;
    RAISE EXCEPTION 'Security Exception: service_role is prohibited from marketplace mutations on public.%.' , TG_TABLE_NAME
      USING ERRCODE = '42501';
  END IF;

  -- AUTH_ADMIN (GoTrue) permitted strictly for new user signup INSERT on customer_profiles when writes enabled
  IF v_ctx = 'AUTH_ADMIN' THEN
    IF TG_TABLE_NAME = 'customer_profiles' AND TG_OP = 'INSERT' AND v_writes_enabled THEN
      RETURN NEW;
    END IF;
    RAISE EXCEPTION 'Security Exception: auth admin write denied on public.% while frozen or non-INSERT.', TG_TABLE_NAME
      USING ERRCODE = '42501';
  END IF;

  -- DBA_DIRECT always requires explicit maintenance_context (prevents accidental/unscoped writes during freeze or live)
  IF v_ctx = 'DBA_DIRECT' THEN
    IF v_has_maint THEN
      RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
    END IF;
    IF NOT v_writes_enabled THEN
      RAISE EXCEPTION 'Marketplace writes are frozen. Direct DBA mutation on public.% requires an active sarvex_internal.maintenance_context.', TG_TABLE_NAME
        USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Global fail-closed write freeze gate for all API roles (anon, authenticated, admin_human)
  IF NOT v_writes_enabled THEN
    RAISE EXCEPTION 'SARVEX MAINTENANCE MODE: Marketplace writes are currently frozen pending verification.'
      USING ERRCODE = '42501';
  END IF;

  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END;
$$;

ALTER FUNCTION sarvex_internal.trg_00_enforce_marketplace_write_freeze() OWNER TO postgres;
REVOKE ALL ON FUNCTION sarvex_internal.trg_00_enforce_marketplace_write_freeze() FROM PUBLIC, anon, authenticated, service_role;

DO $$
DECLARE
  v_tbl TEXT;
BEGIN
  FOREACH v_tbl IN ARRAY ARRAY[
    'customer_profiles', 'seller_shops', 'products', 'cart_items',
    'orders', 'order_items', 'order_idempotency_keys', 'reviews',
    'review_helpful_votes', 'wishlist_items', 'categories', 'customer_addresses',
    'banners', 'seller_payouts'
  ] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS trg_00_enforce_marketplace_write_freeze ON public.%I', v_tbl);
    EXECUTE format(
      'CREATE TRIGGER trg_00_enforce_marketplace_write_freeze BEFORE INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION sarvex_internal.trg_00_enforce_marketplace_write_freeze()',
      v_tbl
    );
  END LOOP;
END $$;

-- ============================================================================
-- 4. OPTION A SCHEMA ADDITIONS, BACKFILL, QUARANTINE & IMMUTABILITY TRIGGER
-- ============================================================================
ALTER TABLE IF EXISTS public.orders
  ADD COLUMN IF NOT EXISTS active_total_amount NUMERIC(12,2),
  ADD COLUMN IF NOT EXISTS cancelled_amount NUMERIC(12,2),
  ADD COLUMN IF NOT EXISTS financial_reconciliation_status TEXT;

ALTER TABLE IF EXISTS public.orders
  ALTER COLUMN financial_reconciliation_status SET DEFAULT 'reconciled';

-- Add soft archive columns on products and seller_shops BEFORE backfill/views
ALTER TABLE IF EXISTS public.products
  ADD COLUMN IF NOT EXISTS is_archived BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS archived_at TIMESTAMPTZ;

ALTER TABLE IF EXISTS public.seller_shops
  ADD COLUMN IF NOT EXISTS is_archived BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS archived_at TIMESTAMPTZ;

-- Deterministic idempotent backfill using explicit maintenance_context
DO $$
DECLARE
  v_ord RECORD;
  v_sum_all NUMERIC(12,2);
  v_sum_active NUMERIC(12,2);
  v_sum_cancelled NUMERIC(12,2);
  v_item_count INTEGER;
  v_has_reconciled_con BOOLEAN := FALSE;
BEGIN
  INSERT INTO sarvex_internal.maintenance_context (
    txid, backend_pid, operation, target_table, target_id
  ) VALUES (
    txid_current(), pg_backend_pid(), 'v4_1_migration_backfill', 'orders', NULL
  );

  FOR v_ord IN
    SELECT
      o.id,
      ROUND(COALESCE(o.total_amount, 0)::numeric, 2) AS orig_total,
      o.active_total_amount,
      o.cancelled_amount,
      o.financial_reconciliation_status
    FROM public.orders o
    ORDER BY o.id
    FOR UPDATE OF o
  LOOP
    SELECT
      COUNT(*)::integer,
      ROUND(COALESCE(SUM(ROUND(ROUND(oi.price_inr, 2) * oi.quantity, 2)), 0), 2),
      ROUND(COALESCE(SUM(ROUND(ROUND(oi.price_inr, 2) * oi.quantity, 2)) FILTER (WHERE oi.item_status <> 'cancelled'), 0), 2),
      ROUND(COALESCE(SUM(ROUND(ROUND(oi.price_inr, 2) * oi.quantity, 2)) FILTER (WHERE oi.item_status = 'cancelled'), 0), 2)
    INTO v_item_count, v_sum_all, v_sum_active, v_sum_cancelled
    FROM public.order_items oi
    WHERE oi.order_id = v_ord.id;

    IF v_item_count > 0 AND v_ord.orig_total = v_sum_all THEN
      UPDATE public.orders
      SET active_total_amount = v_sum_active,
          cancelled_amount = v_sum_cancelled,
          financial_reconciliation_status = 'reconciled'
      WHERE id = v_ord.id
        AND (
          active_total_amount IS DISTINCT FROM v_sum_active
          OR cancelled_amount IS DISTINCT FROM v_sum_cancelled
          OR financial_reconciliation_status IS DISTINCT FROM 'reconciled'
        );
    ELSE
      -- Option A invariant: NEVER rewrite historical orders.total_amount; quarantine mismatch/empty-item orders
      UPDATE public.orders
      SET active_total_amount = v_sum_active,
          cancelled_amount = v_sum_cancelled,
          financial_reconciliation_status = 'quarantined_legacy_mismatch'
      WHERE id = v_ord.id
        AND (
          active_total_amount IS DISTINCT FROM v_sum_active
          OR cancelled_amount IS DISTINCT FROM v_sum_cancelled
          OR financial_reconciliation_status IS DISTINCT FROM 'quarantined_legacy_mismatch'
        );
    END IF;
  END LOOP;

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

ALTER TABLE public.orders
  ALTER COLUMN active_total_amount SET NOT NULL,
  ALTER COLUMN cancelled_amount SET NOT NULL,
  ALTER COLUMN financial_reconciliation_status SET NOT NULL;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.orders'::regclass AND conname = 'orders_active_total_amount_check'
  ) THEN
    ALTER TABLE public.orders
      ADD CONSTRAINT orders_active_total_amount_check CHECK (active_total_amount >= 0);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.orders'::regclass AND conname = 'orders_cancelled_amount_check'
  ) THEN
    ALTER TABLE public.orders
      ADD CONSTRAINT orders_cancelled_amount_check CHECK (cancelled_amount >= 0);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.orders'::regclass AND conname = 'orders_financial_reconciliation_status_check'
  ) THEN
    ALTER TABLE public.orders
      ADD CONSTRAINT orders_financial_reconciliation_status_check
      CHECK (financial_reconciliation_status IN ('reconciled', 'quarantined_legacy_mismatch'));
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.orders'::regclass AND conname = 'orders_option_a_balance_check'
  ) THEN
    ALTER TABLE public.orders
      ADD CONSTRAINT orders_option_a_balance_check
      CHECK (
        financial_reconciliation_status = 'quarantined_legacy_mismatch'
        OR ROUND(total_amount, 2) = ROUND(active_total_amount + cancelled_amount, 2)
      );
  END IF;
END $$;

-- Option A protection trigger on public.orders (fires after trg_00_enforce_marketplace_write_freeze)
CREATE OR REPLACE FUNCTION public.protect_orders_option_a()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
DECLARE
  v_ctx TEXT;
  v_has_maint BOOLEAN := FALSE;
  v_has_recalc BOOLEAN := FALSE;
BEGIN
  v_ctx := sarvex_internal.resolve_caller_context();

  IF v_ctx IN ('SERVICE_ROLE', 'ANON', 'INVALID_CONTEXT') THEN
    RAISE EXCEPTION 'Security Exception: Caller context "%" is not authorized to mutate public.orders.', v_ctx
      USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF v_ctx = 'DBA_DIRECT' THEN
      SELECT EXISTS (
        SELECT 1 FROM sarvex_internal.maintenance_context mc
        WHERE mc.txid = txid_current() AND mc.backend_pid = pg_backend_pid()
          AND (mc.target_table IS NULL OR mc.target_table = 'orders')
      ) INTO v_has_maint;
      IF NOT v_has_maint THEN
        RAISE EXCEPTION 'DBA_DIRECT orders INSERT requires maintenance_context.' USING ERRCODE = '42501';
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  -- TG_OP = 'UPDATE'
  SELECT EXISTS (
    SELECT 1 FROM sarvex_internal.maintenance_context mc
    WHERE mc.txid = txid_current()
      AND mc.backend_pid = pg_backend_pid()
      AND mc.operation IN ('reconcile_quarantined_order', 'v4_1_migration_backfill')
      AND (mc.target_table IS NULL OR mc.target_table = 'orders')
      AND (mc.target_id IS NULL OR mc.target_id = OLD.id)
  ) INTO v_has_maint;

  IF v_ctx = 'DBA_DIRECT' AND v_has_maint THEN
    RETURN NEW;
  END IF;

  -- 1. orders.total_amount is permanently immutable under Option A
  IF NEW.total_amount IS DISTINCT FROM OLD.total_amount THEN
    RAISE EXCEPTION 'Option A Integrity Violation: orders.total_amount is permanently immutable.'
      USING ERRCODE = '42501';
  END IF;

  -- 2. Option A active/cancelled/reconciliation fields require recalculate_order_totals RPC context
  IF NEW.active_total_amount IS DISTINCT FROM OLD.active_total_amount
     OR NEW.cancelled_amount IS DISTINCT FROM OLD.cancelled_amount
     OR NEW.financial_reconciliation_status IS DISTINCT FROM OLD.financial_reconciliation_status THEN
    SELECT EXISTS (
      SELECT 1 FROM sarvex_internal.order_rpc_context orc
      WHERE orc.txid = txid_current()
        AND orc.backend_pid = pg_backend_pid()
        AND orc.operation = 'recalculate_order_totals'
        AND orc.order_id = OLD.id
    ) INTO v_has_recalc;

    IF NOT v_has_recalc THEN
      RAISE EXCEPTION 'Option A Integrity Violation: Financial order totals can only change via internal RPC recalculation.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

ALTER FUNCTION public.protect_orders_option_a() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.protect_orders_option_a() FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS trg_05_protect_orders_option_a ON public.orders;
CREATE TRIGGER trg_05_protect_orders_option_a
  BEFORE INSERT OR UPDATE ON public.orders
  FOR EACH ROW
  EXECUTE FUNCTION public.protect_orders_option_a();

-- Typed DBA reconciliation routine for quarantined legacy orders (non-auto-callable by HTTP roles)
CREATE OR REPLACE FUNCTION sarvex_internal.reconcile_quarantined_order(
  p_order_id UUID,
  p_resolution_note TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
DECLARE
  v_ctx TEXT;
  v_ord RECORD;
  v_sum_all NUMERIC(12,2);
  v_sum_active NUMERIC(12,2);
  v_sum_cancelled NUMERIC(12,2);
  v_item_count INTEGER;
BEGIN
  v_ctx := sarvex_internal.resolve_caller_context();
  IF v_ctx IS DISTINCT FROM 'DBA_DIRECT' THEN
    RAISE EXCEPTION 'Security Exception: reconcile_quarantined_order requires DBA_DIRECT context.'
      USING ERRCODE = '42501';
  END IF;

  IF p_order_id IS NULL THEN
    RAISE EXCEPTION 'Order ID is required.' USING ERRCODE = '22023';
  END IF;

  IF p_resolution_note IS NULL OR length(trim(p_resolution_note)) < 5 THEN
    RAISE EXCEPTION 'Resolution note (min 5 chars) is required for audit trail.' USING ERRCODE = '22023';
  END IF;

  INSERT INTO sarvex_internal.maintenance_context (
    txid, backend_pid, operation, target_table, target_id
  ) VALUES (
    txid_current(), pg_backend_pid(), 'reconcile_quarantined_order', 'orders', p_order_id
  );

  SELECT id, total_amount, financial_reconciliation_status
  INTO v_ord
  FROM public.orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order % not found.', p_order_id USING ERRCODE = 'P0002';
  END IF;

  PERFORM 1 FROM public.order_items WHERE order_id = p_order_id ORDER BY id FOR UPDATE;

  SELECT
    COUNT(*)::integer,
    ROUND(COALESCE(SUM(ROUND(ROUND(oi.price_inr, 2) * oi.quantity, 2)), 0), 2),
    ROUND(COALESCE(SUM(ROUND(ROUND(oi.price_inr, 2) * oi.quantity, 2)) FILTER (WHERE oi.item_status <> 'cancelled'), 0), 2),
    ROUND(COALESCE(SUM(ROUND(ROUND(oi.price_inr, 2) * oi.quantity, 2)) FILTER (WHERE oi.item_status = 'cancelled'), 0), 2)
  INTO v_item_count, v_sum_all, v_sum_active, v_sum_cancelled
  FROM public.order_items oi
  WHERE oi.order_id = p_order_id;

  IF v_item_count = 0 THEN
    RAISE EXCEPTION 'Cannot reconcile order % with 0 order_items rows.', p_order_id USING ERRCODE = '22023';
  END IF;

  UPDATE public.orders
  SET total_amount = v_sum_all,
      active_total_amount = v_sum_active,
      cancelled_amount = v_sum_cancelled,
      financial_reconciliation_status = 'reconciled',
      updated_at = NOW()
  WHERE id = p_order_id;

  INSERT INTO public.admin_audit_logs (
    actor_id, actor_role, action, target_table, target_id, details
  ) VALUES (
    NULL,
    'DBA_DIRECT',
    'order_quarantine_reconciled',
    'orders',
    p_order_id::text,
    jsonb_build_object(
      'old_total_amount', v_ord.total_amount,
      'reconciled_total_amount', v_sum_all,
      'active_total_amount', v_sum_active,
      'cancelled_amount', v_sum_cancelled,
      'note', trim(p_resolution_note)
    )
  );

  DELETE FROM sarvex_internal.maintenance_context
  WHERE txid = txid_current()
    AND backend_pid = pg_backend_pid()
    AND operation = 'reconcile_quarantined_order'
    AND target_id = p_order_id;

  RETURN jsonb_build_object(
    'success', true,
    'order_id', p_order_id,
    'total_amount', v_sum_all,
    'active_total_amount', v_sum_active,
    'cancelled_amount', v_sum_cancelled,
    'financial_reconciliation_status', 'reconciled'
  );
EXCEPTION WHEN OTHERS THEN
  DELETE FROM sarvex_internal.maintenance_context
  WHERE txid = txid_current()
    AND backend_pid = pg_backend_pid()
    AND operation = 'reconcile_quarantined_order'
    AND target_id = p_order_id;
  RAISE;
END;
$$;

ALTER FUNCTION sarvex_internal.reconcile_quarantined_order(UUID, TEXT) OWNER TO postgres;
REVOKE ALL ON FUNCTION sarvex_internal.reconcile_quarantined_order(UUID, TEXT) FROM PUBLIC, anon, authenticated, service_role;

-- ============================================================================
-- 5. SOFT ARCHIVE HELPERS, VIEWS, HARD-DELETE GUARDS & SELECT POLICIES
-- ============================================================================
CREATE OR REPLACE FUNCTION public.is_approved_seller_shop(check_shop_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
  SELECT check_shop_id IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.seller_shops
    WHERE id = check_shop_id
      AND approval_status = 'approved'
      AND COALESCE(is_archived, FALSE) = FALSE
  );
$$;

ALTER FUNCTION public.is_approved_seller_shop(UUID) OWNER TO postgres;

CREATE OR REPLACE FUNCTION public.get_approved_seller_profiles()
RETURNS TABLE (
  id UUID,
  user_id UUID,
  store_name TEXT,
  owner_name TEXT,
  city TEXT,
  state TEXT,
  pincode TEXT,
  status TEXT,
  rating NUMERIC,
  created_at TIMESTAMPTZ
)
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, public, pg_temp
AS $$
  SELECT
    s.id,
    s.owner_id AS user_id,
    s.shop_name AS store_name,
    s.owner_name,
    s.city,
    s.state,
    s.pincode,
    s.approval_status AS status,
    s.rating,
    s.created_at
  FROM public.seller_shops s
  WHERE s.approval_status = 'approved'
    AND COALESCE(s.is_archived, FALSE) = FALSE;
$$;

ALTER FUNCTION public.get_approved_seller_profiles() OWNER TO postgres;

-- Drop-free check before recreating get_seller_order_delivery_header (adds 9th column financial_reconciliation_status)
DO $$
DECLARE
  v_fn_oid OID;
  v_dep_count INTEGER := 0;
BEGIN
  v_fn_oid := to_regprocedure('public.get_seller_order_delivery_header(uuid)');
  IF v_fn_oid IS NOT NULL THEN
    -- If view seller_order_items_view depends on get_seller_order_delivery_header, drop view first safely (0 dependents)
    IF EXISTS (
      SELECT 1 FROM pg_catalog.pg_depend d
      WHERE d.refobjid = to_regclass('public.seller_order_items_view')
        AND d.deptype = 'n'
    ) THEN
      RAISE EXCEPTION 'Cannot upgrade seller_order_items_view: external dependent objects exist.' USING ERRCODE = '2BP01';
    END IF;

    DROP VIEW IF EXISTS public.seller_order_items_view;
    SELECT count(*) INTO v_dep_count
    FROM pg_catalog.pg_depend d
    WHERE d.refobjid = v_fn_oid AND d.deptype IN ('n', 'a');

    IF v_dep_count > 0 THEN
      RAISE EXCEPTION 'Cannot drop get_seller_order_delivery_header(uuid): % dependent objects remain.', v_dep_count USING ERRCODE = '2BP01';
    END IF;

    DROP FUNCTION public.get_seller_order_delivery_header(UUID);
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.get_seller_order_delivery_header(p_order_id UUID)
RETURNS TABLE (
  order_id UUID,
  order_date TIMESTAMPTZ,
  delivery_address TEXT,
  delivery_city TEXT,
  delivery_state TEXT,
  delivery_pincode TEXT,
  delivery_phone TEXT,
  delivery_name TEXT,
  financial_reconciliation_status TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
BEGIN
  IF p_order_id IS NULL THEN
    RETURN;
  END IF;

  IF NOT (
    (auth.uid() IS NOT NULL AND EXISTS (
      SELECT 1
      FROM public.order_items oi
      JOIN public.seller_shops s ON s.id = oi.seller_shop_id
      WHERE oi.order_id = p_order_id
        AND s.owner_id = auth.uid()
        AND s.approval_status = 'approved'
    ))
    OR public.is_sarvex_admin()
  ) THEN
    RETURN;
  END IF;

  RETURN QUERY
  SELECT
    o.id AS order_id,
    o.created_at AS order_date,
    o.shipping_address AS delivery_address,
    o.city AS delivery_city,
    o.state AS delivery_state,
    o.pincode AS delivery_pincode,
    o.customer_phone AS delivery_phone,
    o.customer_name AS delivery_name,
    o.financial_reconciliation_status
  FROM public.orders o
  WHERE o.id = p_order_id;
END;
$$;

ALTER FUNCTION public.get_seller_order_delivery_header(UUID) OWNER TO postgres;

CREATE OR REPLACE VIEW public.seller_order_items_view
WITH (security_barrier = true, security_invoker = true) AS
  SELECT
    oi.id,
    oi.order_id,
    oi.product_id,
    oi.seller_shop_id AS seller_id,
    oi.product_name,
    oi.image_url,
    oi.quantity,
    ROUND(oi.price_inr, 2) AS unit_price,
    ROUND(ROUND(oi.price_inr, 2) * oi.quantity, 2) AS item_subtotal,
    oi.item_status,
    hdr.order_date,
    hdr.delivery_address,
    hdr.delivery_city,
    hdr.delivery_state,
    hdr.delivery_pincode,
    hdr.delivery_phone,
    hdr.delivery_name,
    hdr.financial_reconciliation_status
  FROM public.order_items oi
  JOIN public.seller_shops s ON s.id = oi.seller_shop_id
  CROSS JOIN LATERAL public.get_seller_order_delivery_header(oi.order_id) hdr
  WHERE (
    (s.owner_id = auth.uid() AND s.approval_status = 'approved')
    OR public.is_sarvex_admin()
  );

ALTER VIEW public.seller_order_items_view OWNER TO postgres;
REVOKE ALL ON TABLE public.seller_order_items_view FROM PUBLIC, anon, service_role;
GRANT SELECT ON TABLE public.seller_order_items_view TO authenticated;

-- Update buyer-facing catalog policy to hide archived products & archived shops
DROP POLICY IF EXISTS "Public can view products from approved shops" ON public.products;
CREATE POLICY "Public can view products from approved shops"
  ON public.products FOR SELECT
  USING (
    (public.is_approved_seller_shop(seller_shop_id) AND COALESCE(is_archived, FALSE) = FALSE)
    OR public.is_seller_shop_owner(seller_shop_id)
    OR public.is_sarvex_admin()
  );

-- Remove client hard DELETE policy on products (soft archive replaces DELETE)
DROP POLICY IF EXISTS "Sellers can delete products from their own shop" ON public.products;

-- Hard-delete integrity guards for products and seller_shops
CREATE OR REPLACE FUNCTION public.prevent_referenced_product_delete()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sarvex_internal, public, pg_temp
AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.order_items WHERE product_id = OLD.id)
     OR EXISTS (SELECT 1 FROM public.reviews WHERE product_id = OLD.id)
     OR EXISTS (SELECT 1 FROM public.cart_items WHERE product_id = OLD.id)
     OR EXISTS (SELECT 1 FROM public.wishlist_items WHERE product_id = OLD.id) THEN
    RAISE EXCEPTION 'Archive Policy Violation: Product "%" is referenced by orders, reviews, carts, or wishlists and must be soft-archived (is_archived = TRUE) instead of deleted.', OLD.id
      USING ERRCODE = '23503';
  END IF;
  RETURN OLD;
END;
$$;

ALTER FUNCTION public.prevent_referenced_product_delete() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.prevent_referenced_product_delete() FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS trg_prevent_referenced_product_delete ON public.products;
CREATE TRIGGER trg_prevent_referenced_product_delete
  BEFORE DELETE ON public.products
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_referenced_product_delete();

CREATE OR REPLACE FUNCTION public.prevent_referenced_shop_delete()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sarvex_internal, public, pg_temp
AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.order_items WHERE seller_shop_id = OLD.id)
     OR EXISTS (SELECT 1 FROM public.seller_payouts WHERE seller_shop_id = OLD.id)
     OR EXISTS (SELECT 1 FROM public.products WHERE seller_shop_id = OLD.id) THEN
    RAISE EXCEPTION 'Archive Policy Violation: Seller shop "%" is referenced by orders, payouts, or products and must be soft-archived (is_archived = TRUE) instead of deleted.', OLD.id
      USING ERRCODE = '23503';
  END IF;
  RETURN OLD;
END;
$$;

ALTER FUNCTION public.prevent_referenced_shop_delete() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.prevent_referenced_shop_delete() FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS trg_prevent_referenced_shop_delete ON public.seller_shops;
CREATE TRIGGER trg_prevent_referenced_shop_delete
  BEFORE DELETE ON public.seller_shops
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_referenced_shop_delete();

-- ============================================================================
-- 6. BOOTSTRAP ADMIN SAFETY + HARDENED PROTECTION TRIGGERS
--    (Removes service_role bypass + fixes review FK lock-upgrade deadlock)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.protect_customer_account_role()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
DECLARE
  v_ctx TEXT;
  v_is_admin BOOLEAN := FALSE;
  v_has_approved_shop BOOLEAN := FALSE;
  v_has_bootstrap_maint BOOLEAN := FALSE;
BEGIN
  v_ctx := sarvex_internal.resolve_caller_context();
  v_is_admin := (v_ctx IN ('DBA_DIRECT', 'ADMIN_HUMAN'));

  SELECT EXISTS (
    SELECT 1 FROM sarvex_internal.maintenance_context mc
    WHERE mc.txid = txid_current()
      AND mc.backend_pid = pg_backend_pid()
      AND mc.operation = 'bootstrap_first_admin'
      AND mc.target_table = 'customer_profiles'
  ) INTO v_has_bootstrap_maint;

  IF TG_OP = 'INSERT' THEN
    IF NEW.account_role NOT IN ('customer', 'seller', 'admin') OR NEW.account_role IS NULL THEN
      NEW.account_role := 'customer';
    END IF;

    IF NEW.account_role = 'admin' AND NOT v_is_admin THEN
      IF v_ctx = 'SERVICE_ROLE' AND v_has_bootstrap_maint AND EXISTS (
        SELECT 1 FROM public.sarvex_admin_allowlist a WHERE a.user_id = NEW.owner_id
      ) THEN
        NULL;
      ELSE
        NEW.account_role := 'customer';
      END IF;
    END IF;

    IF NEW.account_role = 'seller' AND NOT v_is_admin THEN
      SELECT EXISTS (
        SELECT 1 FROM public.seller_shops
        WHERE owner_id = NEW.owner_id AND approval_status = 'approved'
      ) INTO v_has_approved_shop;
      IF NOT v_has_approved_shop THEN
        NEW.account_role := 'customer';
      END IF;
    END IF;

  ELSIF TG_OP = 'UPDATE' THEN
    IF NEW.account_role NOT IN ('customer', 'seller', 'admin') THEN
      RAISE EXCEPTION 'Invalid account_role "%": permitted values are customer, seller, admin.', NEW.account_role;
    END IF;

    IF NEW.owner_id IS DISTINCT FROM OLD.owner_id AND NOT v_is_admin THEN
      RAISE EXCEPTION 'Security Exception: Profile ownership cannot be transferred.' USING ERRCODE = '42501';
    END IF;

    IF NEW.account_role IS DISTINCT FROM OLD.account_role AND NOT v_is_admin THEN
      IF NEW.account_role = 'admin' THEN
        IF v_ctx = 'SERVICE_ROLE' AND v_has_bootstrap_maint AND EXISTS (
          SELECT 1 FROM public.sarvex_admin_allowlist a WHERE a.user_id = NEW.owner_id
        ) THEN
          NULL;
        ELSE
          RAISE EXCEPTION 'Security Exception: Admin role cannot be acquired via profile update. Must claim via admin allowlist.'
            USING ERRCODE = '42501';
        END IF;
      ELSIF NEW.account_role = 'seller' THEN
        SELECT EXISTS (
          SELECT 1 FROM public.seller_shops
          WHERE owner_id = NEW.owner_id AND approval_status = 'approved'
        ) INTO v_has_approved_shop;
        IF NOT v_has_approved_shop THEN
          RAISE EXCEPTION 'Security Exception: Seller role requires an approved seller store.' USING ERRCODE = '42501';
        END IF;
      ELSIF NEW.account_role = 'customer' THEN
        NULL;
      ELSE
        RAISE EXCEPTION 'Security Exception: account_role modification is restricted to SARVEX Administrators.' USING ERRCODE = '42501';
      END IF;
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

ALTER FUNCTION public.protect_customer_account_role() OWNER TO postgres;

CREATE OR REPLACE FUNCTION public.bootstrap_first_admin(p_target_email TEXT)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
DECLARE
  v_ctx TEXT;
  v_norm_email TEXT;
  v_target_uid UUID;
  v_email_confirmed TIMESTAMPTZ;
  v_display_name TEXT;
  v_existing_admin_count INTEGER;
BEGIN
  v_ctx := sarvex_internal.resolve_caller_context();
  IF v_ctx NOT IN ('SERVICE_ROLE', 'DBA_DIRECT') THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'Security Exception: bootstrap_first_admin is restricted to service_role or database administrator.',
      'code', '42501'
    );
  END IF;

  v_norm_email := lower(trim(COALESCE(p_target_email, '')));
  IF v_norm_email = '' THEN
    RETURN jsonb_build_object('success', false, 'error', 'Target administrator email is required', 'code', '22023');
  END IF;

  BEGIN
    SELECT
      id,
      email_confirmed_at,
      COALESCE(
        NULLIF(trim(raw_user_meta_data->>'full_name'), ''),
        NULLIF(trim(raw_user_meta_data->>'name'), ''),
        split_part(v_norm_email, '@', 1)
      )
    INTO STRICT v_target_uid, v_email_confirmed, v_display_name
    FROM auth.users
    WHERE lower(trim(email)) = v_norm_email
      AND deleted_at IS NULL;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      RETURN jsonb_build_object('success', false, 'error', 'User record missing in auth.users', 'code', '42501');
    WHEN TOO_MANY_ROWS THEN
      RETURN jsonb_build_object('success', false, 'error', 'Ambiguous user records found for email in auth.users', 'code', '42501');
  END;

  IF v_email_confirmed IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Email verification required before bootstrapping administrator', 'code', '42501');
  END IF;

  LOCK TABLE public.sarvex_admin_allowlist IN EXCLUSIVE MODE;

  SELECT count(*) INTO v_existing_admin_count FROM public.sarvex_admin_allowlist;
  IF v_existing_admin_count > 0 THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'Platform administrator bootstrapping is permanently closed. Administrator(s) already exist.',
      'code', '42501'
    );
  END IF;

  INSERT INTO sarvex_internal.maintenance_context (
    txid, backend_pid, operation, target_table, target_id
  ) VALUES (
    txid_current(), pg_backend_pid(), 'bootstrap_first_admin', 'customer_profiles', NULL
  );

  INSERT INTO public.sarvex_admin_allowlist (id, user_id, email, created_at)
  VALUES (gen_random_uuid(), v_target_uid, v_norm_email, NOW());

  INSERT INTO public.customer_profiles (owner_id, email, display_name, account_role)
  VALUES (v_target_uid, v_norm_email, v_display_name, 'admin')
  ON CONFLICT (owner_id) DO UPDATE
    SET account_role = 'admin',
        email = COALESCE(public.customer_profiles.email, EXCLUDED.email),
        display_name = COALESCE(NULLIF(trim(public.customer_profiles.display_name), ''), EXCLUDED.display_name);

  DELETE FROM sarvex_internal.maintenance_context
  WHERE txid = txid_current() AND backend_pid = pg_backend_pid()
    AND operation = 'bootstrap_first_admin' AND target_table = 'customer_profiles';

  RETURN jsonb_build_object(
    'success', true,
    'message', 'Initial platform administrator seat claimed successfully.',
    'email', v_norm_email
  );
EXCEPTION WHEN OTHERS THEN
  DELETE FROM sarvex_internal.maintenance_context
  WHERE txid = txid_current() AND backend_pid = pg_backend_pid()
    AND operation = 'bootstrap_first_admin' AND target_table = 'customer_profiles';
  RAISE;
END;
$$;

ALTER FUNCTION public.bootstrap_first_admin(TEXT) OWNER TO postgres;

CREATE OR REPLACE FUNCTION public.bootstrap_first_admin_for_user(p_user_id UUID)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
DECLARE
  v_ctx TEXT;
  v_target_uid UUID;
  v_norm_email TEXT;
  v_email_confirmed TIMESTAMPTZ;
  v_display_name TEXT;
  v_existing_seat_id UUID;
  v_existing_admin_count INTEGER;
BEGIN
  v_ctx := sarvex_internal.resolve_caller_context();
  IF v_ctx NOT IN ('SERVICE_ROLE', 'DBA_DIRECT') THEN
    RAISE EXCEPTION 'Security Exception: bootstrap_first_admin_for_user is restricted to service_role or database administrator.'
      USING ERRCODE = '42501';
  END IF;

  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'Target administrator user id is required' USING ERRCODE = '22023';
  END IF;

  BEGIN
    SELECT
      id,
      lower(trim(COALESCE(email, ''))),
      email_confirmed_at,
      COALESCE(
        NULLIF(trim(raw_user_meta_data->>'full_name'), ''),
        NULLIF(trim(raw_user_meta_data->>'name'), ''),
        NULLIF(split_part(lower(trim(COALESCE(email, ''))), '@', 1), ''),
        'Administrator'
      )
    INTO STRICT v_target_uid, v_norm_email, v_email_confirmed, v_display_name
    FROM auth.users
    WHERE id = p_user_id
      AND deleted_at IS NULL;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      RAISE EXCEPTION 'Target user account missing or deleted in auth.users' USING ERRCODE = '42501';
    WHEN TOO_MANY_ROWS THEN
      RAISE EXCEPTION 'Ambiguous user records found for user id in auth.users' USING ERRCODE = '42501';
  END;

  IF v_norm_email = '' OR v_norm_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' THEN
    RAISE EXCEPTION 'Target user email is missing or invalid' USING ERRCODE = '22023';
  END IF;

  IF v_email_confirmed IS NULL THEN
    RAISE EXCEPTION 'Email verification required before bootstrapping administrator' USING ERRCODE = '42501';
  END IF;

  LOCK TABLE public.sarvex_admin_allowlist IN EXCLUSIVE MODE;

  SELECT id INTO v_existing_seat_id
  FROM public.sarvex_admin_allowlist
  WHERE user_id = v_target_uid
    AND lower(trim(email)) = v_norm_email
  LIMIT 1;

  IF v_existing_seat_id IS NOT NULL THEN
    INSERT INTO sarvex_internal.maintenance_context (
      txid, backend_pid, operation, target_table, target_id
    ) VALUES (
      txid_current(), pg_backend_pid(), 'bootstrap_first_admin', 'customer_profiles', NULL
    );

    INSERT INTO public.customer_profiles (owner_id, email, display_name, account_role)
    VALUES (v_target_uid, v_norm_email, v_display_name, 'admin')
    ON CONFLICT (owner_id) DO UPDATE
      SET account_role = 'admin',
          email = COALESCE(public.customer_profiles.email, EXCLUDED.email),
          display_name = COALESCE(NULLIF(trim(public.customer_profiles.display_name), ''), EXCLUDED.display_name);

    DELETE FROM sarvex_internal.maintenance_context
    WHERE txid = txid_current() AND backend_pid = pg_backend_pid()
      AND operation = 'bootstrap_first_admin' AND target_table = 'customer_profiles';

    RETURN jsonb_build_object(
      'success', true,
      'already_admin', true,
      'email', v_norm_email,
      'message', 'This account already holds the initial administrator seat.'
    );
  END IF;

  SELECT count(*) INTO v_existing_admin_count FROM public.sarvex_admin_allowlist;
  IF v_existing_admin_count > 0 THEN
    RETURN jsonb_build_object(
      'success', false,
      'already_admin', false,
      'error', 'First administrator setup is permanently closed because an administrator seat already exists.',
      'code', '42501'
    );
  END IF;

  INSERT INTO sarvex_internal.maintenance_context (
    txid, backend_pid, operation, target_table, target_id
  ) VALUES (
    txid_current(), pg_backend_pid(), 'bootstrap_first_admin', 'customer_profiles', NULL
  );

  INSERT INTO public.sarvex_admin_allowlist (id, user_id, email, created_at)
  VALUES (gen_random_uuid(), v_target_uid, v_norm_email, NOW());

  INSERT INTO public.customer_profiles (owner_id, email, display_name, account_role)
  VALUES (v_target_uid, v_norm_email, v_display_name, 'admin')
  ON CONFLICT (owner_id) DO UPDATE
    SET account_role = 'admin',
        email = COALESCE(public.customer_profiles.email, EXCLUDED.email),
        display_name = COALESCE(NULLIF(trim(public.customer_profiles.display_name), ''), EXCLUDED.display_name);

  DELETE FROM sarvex_internal.maintenance_context
  WHERE txid = txid_current() AND backend_pid = pg_backend_pid()
    AND operation = 'bootstrap_first_admin' AND target_table = 'customer_profiles';

  RETURN jsonb_build_object(
    'success', true,
    'already_admin', false,
    'email', v_norm_email,
    'message', 'The first SARVEX administrator seat was assigned.'
  );
EXCEPTION WHEN OTHERS THEN
  DELETE FROM sarvex_internal.maintenance_context
  WHERE txid = txid_current() AND backend_pid = pg_backend_pid()
    AND operation = 'bootstrap_first_admin' AND target_table = 'customer_profiles';
  RAISE;
END;
$$;

ALTER FUNCTION public.bootstrap_first_admin_for_user(UUID) OWNER TO postgres;

-- Tighten has_verified_purchase (remove service_role bypass)
CREATE OR REPLACE FUNCTION public.has_verified_purchase(check_customer_id UUID, check_product_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
DECLARE
  v_ctx TEXT;
  v_caller_uid UUID;
BEGIN
  IF check_customer_id IS NULL OR check_product_id IS NULL THEN
    RETURN FALSE;
  END IF;

  v_ctx := sarvex_internal.resolve_caller_context();
  v_caller_uid := auth.uid();

  IF v_ctx IN ('DBA_DIRECT', 'ADMIN_HUMAN') THEN
    NULL;
  ELSIF v_ctx = 'AUTHENTICATED' AND v_caller_uid IS NOT NULL AND v_caller_uid = check_customer_id THEN
    NULL;
  ELSE
    RETURN FALSE;
  END IF;

  RETURN EXISTS (
    SELECT 1 FROM public.orders o
    JOIN public.order_items oi ON oi.order_id = o.id
    WHERE o.customer_id = check_customer_id
      AND oi.product_id = check_product_id
      AND o.status = 'delivered'
      AND oi.item_status = 'delivered'
  );
END;
$$;

ALTER FUNCTION public.has_verified_purchase(UUID, UUID) OWNER TO postgres;

-- Tighten protect_seller_shop_status (block service_role + handle soft archive timestamps)
CREATE OR REPLACE FUNCTION public.protect_seller_shop_status()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
DECLARE
  v_ctx TEXT;
BEGIN
  v_ctx := sarvex_internal.resolve_caller_context();

  IF v_ctx IN ('SERVICE_ROLE', 'ANON', 'INVALID_CONTEXT') THEN
    RAISE EXCEPTION 'Security Exception: Caller context "%" cannot mutate seller_shops.', v_ctx USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF v_ctx NOT IN ('DBA_DIRECT', 'ADMIN_HUMAN') THEN
      NEW.approval_status := 'pending';
      NEW.commission_rate := 10.0;
      NEW.rating := 0.0;
      NEW.is_archived := FALSE;
      NEW.archived_at := NULL;
      NEW.owner_id := auth.uid();
      IF NEW.owner_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required to register a seller store.' USING ERRCODE = '42501';
      END IF;
    ELSIF COALESCE(NEW.is_archived, FALSE) THEN
      NEW.archived_at := COALESCE(NEW.archived_at, NOW());
    ELSE
      NEW.is_archived := FALSE;
      NEW.archived_at := NULL;
    END IF;
  ELSIF TG_OP = 'UPDATE' THEN
    IF v_ctx NOT IN ('DBA_DIRECT', 'ADMIN_HUMAN') THEN
      IF NEW.approval_status IS DISTINCT FROM OLD.approval_status THEN
        RAISE EXCEPTION 'Security Exception: Only SARVEX administrators can alter shop approval_status.' USING ERRCODE = '42501';
      END IF;
      IF NEW.owner_id IS DISTINCT FROM OLD.owner_id THEN
        RAISE EXCEPTION 'Security Exception: Shop ownership transfer is restricted to administrators.' USING ERRCODE = '42501';
      END IF;
      IF NEW.commission_rate IS DISTINCT FROM OLD.commission_rate THEN
        RAISE EXCEPTION 'Security Exception: Sellers cannot modify their platform commission rate.' USING ERRCODE = '42501';
      END IF;
      IF NEW.rating IS DISTINCT FROM OLD.rating THEN
        RAISE EXCEPTION 'Security Exception: Sellers cannot alter shop rating.' USING ERRCODE = '42501';
      END IF;
      IF COALESCE(OLD.is_archived, FALSE) = TRUE AND COALESCE(NEW.is_archived, FALSE) = FALSE THEN
        RAISE EXCEPTION 'Security Exception: Only SARVEX administrators can reactivate an archived seller shop.' USING ERRCODE = '42501';
      END IF;
      IF OLD.approval_status IN ('approved', 'suspended') AND (
         NEW.bank_account IS DISTINCT FROM OLD.bank_account OR
         NEW.ifsc_code IS DISTINCT FROM OLD.ifsc_code OR
         NEW.upi_id IS DISTINCT FROM OLD.upi_id OR
         NEW.kyc_document_path IS DISTINCT FROM OLD.kyc_document_path
      ) THEN
        RAISE EXCEPTION 'Security Exception: Modifying verified banking payout or KYC details requires administrator review.' USING ERRCODE = '42501';
      END IF;
    END IF;

    IF NEW.is_archived IS DISTINCT FROM OLD.is_archived THEN
      NEW.archived_at := CASE WHEN COALESCE(NEW.is_archived, FALSE) THEN COALESCE(NEW.archived_at, NOW()) ELSE NULL END;
    ELSIF NOT COALESCE(NEW.is_archived, FALSE) THEN
      NEW.archived_at := NULL;
    END IF;
  END IF;

  NEW.updated_at := NOW();
  RETURN NEW;
END;
$$;

ALTER FUNCTION public.protect_seller_shop_status() OWNER TO postgres;

-- Tighten protect_product_fields (remove service_role bypass + archive timestamp integrity)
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
BEGIN
  v_ctx := sarvex_internal.resolve_caller_context();
  v_is_admin := (v_ctx IN ('DBA_DIRECT', 'ADMIN_HUMAN'));

  IF v_ctx IN ('SERVICE_ROLE', 'ANON', 'INVALID_CONTEXT') THEN
    RAISE EXCEPTION 'Security Exception: Caller context "%" is not permitted to mutate products.', v_ctx USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NOT v_is_admin THEN
      NEW.rating := 0.0;
      NEW.rating_count := 0;
      NEW.is_featured := FALSE;
      NEW.badge := NULL;
      NEW.is_archived := FALSE;
      NEW.archived_at := NULL;
      NEW.created_at := NOW();
      NEW.updated_at := NOW();

      IF NOT public.is_seller_shop_owner(NEW.seller_shop_id) THEN
        RAISE EXCEPTION 'Security Exception: Cannot create products for a shop you do not own or an unapproved shop.'
          USING ERRCODE = '42501';
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  -- TG_OP = 'UPDATE'
  -- Always inspect order_rpc_context first when stock_quantity changes so RPC deltas remain verified even for admin buyers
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
        RAISE EXCEPTION 'Security Exception: Product stock_quantity cannot be NULL or negative.' USING ERRCODE = '23514';
      END IF;
      IF (NEW.stock_quantity - COALESCE(OLD.stock_quantity, 0)) IS DISTINCT FROM v_ctx_delta THEN
        RAISE EXCEPTION 'Security Exception: Product stock_quantity change does not match authorized order delta.' USING ERRCODE = '42501';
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
          RAISE EXCEPTION 'Security Exception: Checkout stock deduction failed relational order verification.' USING ERRCODE = '42501';
        END IF;
      ELSIF v_ctx_op = 'cancel_order_stock' THEN
        SELECT s.owner_id, s.approval_status INTO v_shop_owner, v_shop_status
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
          RAISE EXCEPTION 'Security Exception: Cancellation stock restoration failed relational order verification.' USING ERRCODE = '42501';
        END IF;
      END IF;

      NEW.updated_at := NOW();
      RETURN NEW;
    END IF;
  END IF;

  IF NEW.is_archived IS DISTINCT FROM OLD.is_archived THEN
    NEW.archived_at := CASE WHEN NEW.is_archived THEN COALESCE(NEW.archived_at, NOW()) ELSE NULL END;
  ELSIF NOT COALESCE(NEW.is_archived, FALSE) THEN
    NEW.archived_at := NULL;
  END IF;

  IF v_is_admin THEN
    NEW.id := OLD.id;
    NEW.created_at := OLD.created_at;
    NEW.updated_at := NOW();
    RETURN NEW;
  END IF;

  NEW.id := OLD.id;
  NEW.created_at := OLD.created_at;

  IF NEW.rating IS DISTINCT FROM OLD.rating OR NEW.rating_count IS DISTINCT FROM OLD.rating_count THEN
    DECLARE
      v_auth_avg numeric;
      v_auth_count integer;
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
      RAISE EXCEPTION 'Security Exception: Cannot modify products belonging to another seller.' USING ERRCODE = '42501';
    END IF;
    IF NEW.seller_shop_id IS DISTINCT FROM OLD.seller_shop_id THEN
      RAISE EXCEPTION 'Security Exception: Product shop assignment cannot be altered.' USING ERRCODE = '42501';
    END IF;
    IF NEW.is_featured IS DISTINCT FROM OLD.is_featured THEN
      RAISE EXCEPTION 'Security Exception: Only SARVEX administrators can designate featured products.' USING ERRCODE = '42501';
    END IF;
    IF NEW.badge IS DISTINCT FROM OLD.badge THEN
      RAISE EXCEPTION 'Security Exception: Only SARVEX administrators can alter product assurance badges.' USING ERRCODE = '42501';
    END IF;
  END IF;

  NEW.updated_at := NOW();
  RETURN NEW;
END;
$$;

ALTER FUNCTION public.protect_product_fields() OWNER TO postgres;

-- Review FK lock-upgrade deadlock prevention: lock products FOR NO KEY UPDATE BEFORE FK FOR KEY SHARE
CREATE OR REPLACE FUNCTION public.trg_05_lock_product_for_review()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
  v_first UUID;
  v_second UUID;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.product_id IS NOT NULL THEN
      PERFORM 1 FROM public.products WHERE id = NEW.product_id FOR NO KEY UPDATE;
    END IF;
    RETURN NEW;
  ELSIF TG_OP = 'DELETE' THEN
    IF OLD.product_id IS NOT NULL THEN
      PERFORM 1 FROM public.products WHERE id = OLD.product_id FOR NO KEY UPDATE;
    END IF;
    RETURN OLD;
  ELSE
    -- UPDATE: deterministically sort OLD.product_id & NEW.product_id
    IF OLD.product_id IS DISTINCT FROM NEW.product_id THEN
      v_first := LEAST(OLD.product_id, NEW.product_id);
      v_second := GREATEST(OLD.product_id, NEW.product_id);
      IF v_first IS NOT NULL THEN
        PERFORM 1 FROM public.products WHERE id = v_first FOR NO KEY UPDATE;
      END IF;
      IF v_second IS NOT NULL AND v_second IS DISTINCT FROM v_first THEN
        PERFORM 1 FROM public.products WHERE id = v_second FOR NO KEY UPDATE;
      END IF;
    ELSIF NEW.product_id IS NOT NULL THEN
      PERFORM 1 FROM public.products WHERE id = NEW.product_id FOR NO KEY UPDATE;
    END IF;
    RETURN NEW;
  END IF;
END;
$$;

ALTER FUNCTION public.trg_05_lock_product_for_review() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.trg_05_lock_product_for_review() FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS trg_05_lock_product_for_review ON public.reviews;
CREATE TRIGGER trg_05_lock_product_for_review
  BEFORE INSERT OR UPDATE OR DELETE ON public.reviews
  FOR EACH ROW
  EXECUTE FUNCTION public.trg_05_lock_product_for_review();

CREATE OR REPLACE FUNCTION public.sync_product_review_stats()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
  target_product_id UUID;
  avg_score NUMERIC;
  rev_count INTEGER;
BEGIN
  IF TG_OP = 'DELETE' THEN
    target_product_id := OLD.product_id;
  ELSE
    target_product_id := NEW.product_id;
  END IF;

  IF target_product_id IS NOT NULL THEN
    PERFORM 1 FROM public.products WHERE id = target_product_id FOR NO KEY UPDATE;

    SELECT COALESCE(ROUND(AVG(rating)::numeric, 1), 0.0), COUNT(*)
    INTO avg_score, rev_count
    FROM public.reviews
    WHERE product_id = target_product_id;

    UPDATE public.products
    SET rating = avg_score, rating_count = rev_count, updated_at = NOW()
    WHERE id = target_product_id;
  END IF;

  IF TG_OP = 'UPDATE' AND OLD.product_id IS DISTINCT FROM NEW.product_id AND OLD.product_id IS NOT NULL THEN
    PERFORM 1 FROM public.products WHERE id = OLD.product_id FOR NO KEY UPDATE;

    SELECT COALESCE(ROUND(AVG(rating)::numeric, 1), 0.0), COUNT(*)
    INTO avg_score, rev_count
    FROM public.reviews
    WHERE product_id = OLD.product_id;

    UPDATE public.products
    SET rating = avg_score, rating_count = rev_count, updated_at = NOW()
    WHERE id = OLD.product_id;
  END IF;

  RETURN NULL;
END;
$$;

ALTER FUNCTION public.sync_product_review_stats() OWNER TO postgres;

-- Strict RPC-only trigger on public.order_items (no direct UPDATE by sellers, admins, or service_role)
CREATE OR REPLACE FUNCTION public.protect_order_item_fields()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
DECLARE
  v_ctx TEXT;
  v_is_admin BOOLEAN := FALSE;
  v_has_maint BOOLEAN := FALSE;
  v_rpc_op TEXT;
  v_shop_owner UUID;
  v_shop_status TEXT;
  v_order_customer UUID;
  v_order_recon TEXT;
BEGIN
  v_ctx := sarvex_internal.resolve_caller_context();
  v_is_admin := (v_ctx IN ('DBA_DIRECT', 'ADMIN_HUMAN'));

  IF v_ctx IN ('SERVICE_ROLE', 'ANON', 'INVALID_CONTEXT') THEN
    RAISE EXCEPTION 'Security Exception: Caller context "%" cannot modify order_items.', v_ctx USING ERRCODE = '42501';
  END IF;

  IF v_ctx = 'DBA_DIRECT' THEN
    SELECT EXISTS (
      SELECT 1 FROM sarvex_internal.maintenance_context mc
      WHERE mc.txid = txid_current() AND mc.backend_pid = pg_backend_pid()
        AND (mc.target_table IS NULL OR mc.target_table = 'order_items')
        AND (mc.target_id IS NULL OR mc.target_id = OLD.id)
    ) INTO v_has_maint;
    IF v_has_maint THEN
      RETURN NEW;
    END IF;
  END IF;

  -- Require explicit active order_rpc_context entry bound to this txid + pid + row
  SELECT orc.operation
  INTO v_rpc_op
  FROM sarvex_internal.order_rpc_context orc
  WHERE orc.txid = txid_current()
    AND orc.backend_pid = pg_backend_pid()
    AND orc.order_id = OLD.order_id
    AND orc.order_item_id = OLD.id
    AND orc.operation IN ('cancel_order_item', 'update_item_status')
  LIMIT 1;

  IF v_rpc_op IS NULL THEN
    RAISE EXCEPTION 'Security Exception: Direct order_items updates are prohibited; use cancel_sarvex_order_item or update_sarvex_order_items_status RPC.'
      USING ERRCODE = '42501';
  END IF;

  IF (to_jsonb(NEW) - 'item_status') IS DISTINCT FROM (to_jsonb(OLD) - 'item_status') THEN
    RAISE EXCEPTION 'Security Exception: Only item_status may be modified on order_items.' USING ERRCODE = '42501';
  END IF;

  IF NEW.item_status IS NULL THEN
    RAISE EXCEPTION 'Security Exception: Order item status cannot be NULL.' USING ERRCODE = '23502';
  END IF;

  -- Terminal states are immutable
  IF OLD.item_status IN ('delivered', 'cancelled') THEN
    RAISE EXCEPTION 'Immutable State Violation: Cannot alter order item from terminal status "%".', OLD.item_status
      USING ERRCODE = '22023';
  END IF;

  SELECT o.customer_id, o.financial_reconciliation_status
  INTO v_order_customer, v_order_recon
  FROM public.orders o
  WHERE o.id = OLD.order_id;

  IF v_order_recon IS DISTINCT FROM 'reconciled' THEN
    RAISE EXCEPTION 'Quarantine Policy: Order % requires DBA reconciliation before item updates.', OLD.order_id
      USING ERRCODE = '22023';
  END IF;

  IF v_rpc_op = 'cancel_order_item' THEN
    IF NEW.item_status IS DISTINCT FROM 'cancelled' THEN
      RAISE EXCEPTION 'Invalid cancellation status "%".', NEW.item_status USING ERRCODE = '22023';
    END IF;

    IF v_is_admin THEN
      RETURN NEW;
    END IF;

    SELECT s.owner_id, s.approval_status INTO v_shop_owner, v_shop_status
    FROM public.seller_shops s
    WHERE s.id = OLD.seller_shop_id;

    IF OLD.item_status IN ('placed', 'confirmed') AND (
      (auth.uid() IS NOT NULL AND v_order_customer = auth.uid())
      OR (auth.uid() IS NOT NULL AND v_shop_owner = auth.uid() AND v_shop_status = 'approved')
    ) THEN
      RETURN NEW;
    END IF;

    RAISE EXCEPTION 'Unauthorized: Order item is not eligible for cancellation in status "%".', OLD.item_status
      USING ERRCODE = '42501';
  END IF;

  -- v_rpc_op = 'update_item_status'
  IF NEW.item_status = 'cancelled' THEN
    RAISE EXCEPTION 'Stock Policy: Cancellation must use cancel_sarvex_order_item RPC.' USING ERRCODE = '22023';
  END IF;

  IF v_is_admin THEN
    IF (OLD.item_status = 'placed' AND NEW.item_status IN ('confirmed', 'packed', 'shipped', 'out_for_delivery', 'delivered'))
       OR (OLD.item_status = 'confirmed' AND NEW.item_status IN ('packed', 'shipped', 'out_for_delivery', 'delivered'))
       OR (OLD.item_status = 'packed' AND NEW.item_status IN ('shipped', 'out_for_delivery', 'delivered'))
       OR (OLD.item_status = 'shipped' AND NEW.item_status IN ('out_for_delivery', 'delivered'))
       OR (OLD.item_status = 'out_for_delivery' AND NEW.item_status = 'delivered') THEN
      RETURN NEW;
    END IF;
    RAISE EXCEPTION 'Invalid admin transition from "%" to "%".', OLD.item_status, NEW.item_status USING ERRCODE = '22023';
  END IF;

  -- Verified approved seller owning item: strictly placed -> confirmed -> packed -> shipped (NO confirmed -> shipped shortcut)
  SELECT s.owner_id, s.approval_status INTO v_shop_owner, v_shop_status
  FROM public.seller_shops s
  WHERE s.id = OLD.seller_shop_id;

  IF auth.uid() IS NULL OR v_shop_owner IS DISTINCT FROM auth.uid() OR v_shop_status IS DISTINCT FROM 'approved' THEN
    RAISE EXCEPTION 'Unauthorized: Only the approved owning seller or admin may fulfill this item.' USING ERRCODE = '42501';
  END IF;

  IF (OLD.item_status = 'placed' AND NEW.item_status = 'confirmed')
     OR (OLD.item_status = 'confirmed' AND NEW.item_status = 'packed')
     OR (OLD.item_status = 'packed' AND NEW.item_status = 'shipped') THEN
    RETURN NEW;
  END IF;

  RAISE EXCEPTION 'Invalid seller fulfillment transition from "%" to "%" (strictly placed->confirmed->packed->shipped).',
    OLD.item_status, NEW.item_status
    USING ERRCODE = '22023';
END;
$$;

ALTER FUNCTION public.protect_order_item_fields() OWNER TO postgres;

-- Update admin governance audit trigger to also track product/shop archiving cleanly
CREATE OR REPLACE FUNCTION public.log_admin_governance_action()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
DECLARE
  v_action TEXT;
  v_target_id TEXT;
  v_details JSONB;
BEGIN
  IF NOT public.is_sarvex_admin() THEN
    RETURN NULL;
  END IF;

  IF TG_TABLE_NAME = 'seller_shops' AND TG_OP = 'UPDATE' THEN
    IF NEW.approval_status IS NOT DISTINCT FROM OLD.approval_status
       AND NEW.commission_rate IS NOT DISTINCT FROM OLD.commission_rate
       AND NEW.is_archived IS NOT DISTINCT FROM OLD.is_archived THEN
      RETURN NULL;
    END IF;
    v_action := CASE
      WHEN NEW.is_archived IS DISTINCT FROM OLD.is_archived THEN
        CASE WHEN NEW.is_archived THEN 'seller_shop_archived' ELSE 'seller_shop_unarchived' END
      WHEN NEW.approval_status IS DISTINCT FROM OLD.approval_status THEN 'seller_status_changed'
      ELSE 'seller_commission_changed'
    END;
    v_target_id := NEW.id::text;
    v_details := jsonb_build_object(
      'shop_name', NEW.shop_name,
      'old_status', OLD.approval_status,
      'new_status', NEW.approval_status,
      'old_commission', OLD.commission_rate,
      'new_commission', NEW.commission_rate,
      'is_archived', NEW.is_archived
    );
  ELSIF TG_TABLE_NAME = 'products' THEN
    IF TG_OP = 'UPDATE'
       AND NEW.is_featured IS NOT DISTINCT FROM OLD.is_featured
       AND NEW.badge IS NOT DISTINCT FROM OLD.badge
       AND NEW.is_archived IS NOT DISTINCT FROM OLD.is_archived THEN
      RETURN NULL;
    END IF;
    v_action := CASE
      WHEN TG_OP = 'DELETE' THEN 'product_deleted'
      WHEN NEW.is_archived IS DISTINCT FROM OLD.is_archived THEN
        CASE WHEN NEW.is_archived THEN 'product_archived' ELSE 'product_unarchived' END
      ELSE 'product_moderated'
    END;
    v_target_id := COALESCE(NEW.id, OLD.id)::text;
    v_details := jsonb_build_object(
      'product_name', COALESCE(NEW.product_name, OLD.product_name),
      'badge', COALESCE(NEW.badge, OLD.badge),
      'is_featured', COALESCE(NEW.is_featured, OLD.is_featured),
      'is_archived', COALESCE(NEW.is_archived, OLD.is_archived)
    );
  ELSIF TG_TABLE_NAME IN ('categories', 'banners', 'seller_payouts') THEN
    v_action := TG_TABLE_NAME || '_' || lower(TG_OP);
    v_target_id := COALESCE(NEW.id, OLD.id)::text;
    v_details := COALESCE(to_jsonb(NEW), to_jsonb(OLD));
  ELSE
    RETURN NULL;
  END IF;

  INSERT INTO public.admin_audit_logs (actor_id, actor_role, action, target_table, target_id, details)
  VALUES (
    auth.uid(),
    COALESCE(NULLIF(current_setting('request.jwt.claim.role', true), ''), session_user),
    v_action,
    TG_TABLE_NAME,
    v_target_id,
    COALESCE(v_details, '{}'::jsonb)
  );

  RETURN NULL;
END;
$$;

ALTER FUNCTION public.log_admin_governance_action() OWNER TO postgres;

-- ============================================================================
-- 7. HARDENED TRANSACTIONAL MARKETPLACE RPCS (CANONICAL L1->L2->L3->L4 LOCKS)
-- ============================================================================

-- 7a. Hardened place_sarvex_order (L3 -> L4 locks, Option A totals, archive checks, write freeze)
CREATE OR REPLACE FUNCTION public.place_sarvex_order(
  p_customer_name TEXT,
  p_customer_phone TEXT,
  p_customer_email TEXT,
  p_shipping_address TEXT,
  p_city TEXT,
  p_state TEXT,
  p_pincode TEXT,
  p_items JSONB,
  p_idempotency_key TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
DECLARE
  v_ctx TEXT;
  v_order_id UUID := gen_random_uuid();
  v_order_code TEXT;
  v_customer_id UUID;
  v_lock_time TIMESTAMPTZ;
  v_recent_orders_count INTEGER := 0;
  v_calculated_total NUMERIC(12,2) := 0;
  v_unit_price NUMERIC(12,2);
  v_item_subtotal NUMERIC(12,2);
  v_commission_rate NUMERIC;
  v_commission_amount NUMERIC(12,2);
  v_seller_payable NUMERIC(12,2);
  v_group RECORD;
  v_prod RECORD;
  v_elem JSONB;
  v_attempts INTEGER := 0;
  v_constraint_name TEXT;
  v_cached_response JSONB;
  v_cached_hash TEXT;
  v_payload_hash TEXT;
  v_result JSONB;
  v_clean_key TEXT;
  v_order_item_id UUID;
BEGIN
  IF NOT sarvex_internal.is_marketplace_writes_enabled() THEN
    RAISE EXCEPTION 'SARVEX MAINTENANCE MODE: Marketplace writes are currently frozen pending verification.'
      USING ERRCODE = '42501';
  END IF;

  v_ctx := sarvex_internal.resolve_caller_context();
  IF v_ctx IN ('SERVICE_ROLE', 'ANON', 'INVALID_CONTEXT', 'AUTH_ADMIN') THEN
    RAISE EXCEPTION 'Security Exception: Caller context "%" is prohibited from placing orders.', v_ctx
      USING ERRCODE = '42501';
  END IF;

  v_customer_id := auth.uid();
  IF v_customer_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required: You must be logged in with a SARVEX account to place an order.'
      USING ERRCODE = '42501';
  END IF;

  IF p_idempotency_key IS NOT NULL AND TRIM(p_idempotency_key) != '' THEN
    v_clean_key := TRIM(p_idempotency_key);
    IF LENGTH(v_clean_key) > 128 THEN
      RAISE EXCEPTION 'Idempotency key must not exceed 128 characters.' USING ERRCODE = '22023';
    END IF;

    v_payload_hash := pg_catalog.encode(
      pg_catalog.sha256(
        pg_catalog.convert_to(
          TRIM(COALESCE(p_customer_name, '')) || '|' ||
          TRIM(COALESCE(p_customer_phone, '')) || '|' ||
          COALESCE(TRIM(p_customer_email), '') || '|' ||
          TRIM(COALESCE(p_shipping_address, '')) || '|' ||
          TRIM(COALESCE(p_city, '')) || '|' ||
          TRIM(COALESCE(p_state, '')) || '|' ||
          TRIM(COALESCE(p_pincode, '')) || '|' ||
          COALESCE(p_items::text, ''),
          'UTF8'
        )
      ),
      'hex'
    );

    PERFORM pg_advisory_xact_lock(hashtextextended('sarvex_order_idempotency:' || v_customer_id::text || ':' || v_clean_key, 0));

    SELECT response_payload, request_hash
    INTO v_cached_response, v_cached_hash
    FROM public.order_idempotency_keys
    WHERE customer_id = v_customer_id
      AND idempotency_key = v_clean_key
      AND created_at >= (NOW() - INTERVAL '24 hours');

    IF v_cached_response IS NOT NULL THEN
      IF v_cached_hash IS NOT NULL AND v_cached_hash <> '' AND v_cached_hash <> v_payload_hash THEN
        RAISE EXCEPTION 'Idempotency key violation: The provided idempotency key was previously used with a different order request payload.'
          USING ERRCODE = '42804';
      END IF;
      RETURN v_cached_response;
    END IF;
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended('sarvex_order_velocity:' || v_customer_id::text, 0));
  v_lock_time := clock_timestamp();

  SELECT count(*) INTO v_recent_orders_count
  FROM public.orders
  WHERE customer_id = v_customer_id
    AND created_at >= (v_lock_time - INTERVAL '10 minutes');

  IF v_recent_orders_count >= 5 THEN
    RAISE EXCEPTION 'SARVEX SECURITY: Order velocity limit exceeded (max 5 orders per 10 minutes). Please wait before placing another order.'
      USING ERRCODE = 'P0001';
  END IF;

  IF p_customer_name IS NULL OR LENGTH(TRIM(p_customer_name)) = 0 OR LENGTH(TRIM(p_customer_name)) > 100 THEN
    RAISE EXCEPTION 'Customer name is required and must not exceed 100 characters.' USING ERRCODE = '22023';
  END IF;
  IF p_customer_phone IS NULL OR TRIM(p_customer_phone) !~ '^[0-9]{10}$' THEN
    RAISE EXCEPTION 'Valid 10-digit customer phone number is required.' USING ERRCODE = '22023';
  END IF;
  IF p_shipping_address IS NULL OR LENGTH(TRIM(p_shipping_address)) < 5 OR LENGTH(TRIM(p_shipping_address)) > 300 THEN
    RAISE EXCEPTION 'Detailed delivery address must be between 5 and 300 characters.' USING ERRCODE = '22023';
  END IF;
  IF p_city IS NULL OR LENGTH(TRIM(p_city)) = 0 OR LENGTH(TRIM(p_city)) > 100 THEN
    RAISE EXCEPTION 'City is required and must not exceed 100 characters.' USING ERRCODE = '22023';
  END IF;
  IF p_state IS NULL OR LENGTH(TRIM(p_state)) = 0 OR LENGTH(TRIM(p_state)) > 100 THEN
    RAISE EXCEPTION 'State is required and must not exceed 100 characters.' USING ERRCODE = '22023';
  END IF;
  IF p_pincode IS NULL OR TRIM(p_pincode) !~ '^[1-9][0-9]{5}$' THEN
    RAISE EXCEPTION 'Valid 6-digit Indian PIN code is required (first digit must be 1-9).' USING ERRCODE = '22023';
  END IF;

  IF p_customer_email IS NOT NULL AND TRIM(p_customer_email) != '' THEN
    IF LENGTH(TRIM(p_customer_email)) > 150 OR
       TRIM(p_customer_email) !~* '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$' THEN
      RAISE EXCEPTION 'Invalid customer email address format.' USING ERRCODE = '22023';
    END IF;
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) != 'array' OR jsonb_array_length(p_items) = 0 OR jsonb_array_length(p_items) > 50 THEN
    RAISE EXCEPTION 'Cart must contain between 1 and 50 entries. Cannot place order.' USING ERRCODE = '22023';
  END IF;

  FOR v_elem IN SELECT * FROM jsonb_array_elements(p_items)
  LOOP
    IF jsonb_typeof(v_elem) != 'object' THEN
      RAISE EXCEPTION 'Each cart item must be a JSON object.' USING ERRCODE = '22023';
    END IF;
    IF (v_elem->>'product_id') IS NULL OR
       (v_elem->>'product_id') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
      RAISE EXCEPTION 'Invalid or missing product_id UUID in cart items.' USING ERRCODE = '22023';
    END IF;
    IF (v_elem->>'quantity') IS NULL OR
       (v_elem->>'quantity') !~ '^[1-9][0-9]{0,2}$' OR
       (v_elem->>'quantity')::integer > 50 THEN
      RAISE EXCEPTION 'Invalid quantity in cart items: must be a positive integer between 1 and 50.' USING ERRCODE = '22023';
    END IF;
  END LOOP;

  -- Canonical lock order L3 (seller_shops sorted) -> L4 (products sorted FOR NO KEY UPDATE)
  PERFORM 1
  FROM public.seller_shops s
  WHERE s.id IN (
    SELECT DISTINCT p.seller_shop_id
    FROM public.products p
    WHERE p.id IN (SELECT DISTINCT (item->>'product_id')::UUID FROM jsonb_array_elements(p_items) AS item)
      AND p.seller_shop_id IS NOT NULL
  )
  ORDER BY s.id
  FOR SHARE;

  FOR v_group IN
    SELECT
      (item->>'product_id')::UUID AS prod_id,
      SUM((item->>'quantity')::INTEGER) AS total_qty
    FROM jsonb_array_elements(p_items) AS item
    GROUP BY (item->>'product_id')::UUID
    ORDER BY (item->>'product_id')::UUID
  LOOP
    IF v_group.total_qty <= 0 OR v_group.total_qty > 50 THEN
      RAISE EXCEPTION 'Invalid quantity: Total items per product must be between 1 and 50.' USING ERRCODE = '22023';
    END IF;

    SELECT
      p.id,
      p.product_name,
      p.price_inr,
      p.stock_quantity,
      p.seller_shop_id,
      p.image_url,
      COALESCE(p.is_archived, FALSE) AS product_archived
    INTO v_prod
    FROM public.products p
    WHERE p.id = v_group.prod_id
    FOR NO KEY UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Product with ID % does not exist.', v_group.prod_id USING ERRCODE = 'P0002';
    END IF;

    IF v_prod.product_archived THEN
      RAISE EXCEPTION 'Product "%" has been archived and is no longer available for purchase.', v_prod.product_name
        USING ERRCODE = '22023';
    END IF;

    DECLARE
      v_shop_rec RECORD;
    BEGIN
      SELECT id, shop_name, approval_status, COALESCE(is_archived, FALSE) AS shop_archived, COALESCE(commission_rate, 10.0) AS commission_rate
      INTO v_shop_rec
      FROM public.seller_shops
      WHERE id = v_prod.seller_shop_id;

      IF NOT FOUND OR v_shop_rec.approval_status IS DISTINCT FROM 'approved' OR v_shop_rec.shop_archived THEN
        RAISE EXCEPTION 'Product "%" cannot be purchased because its seller store is inactive, archived, or unapproved.',
          v_prod.product_name USING ERRCODE = '22023';
      END IF;
    END;

    IF v_prod.stock_quantity IS NULL OR v_prod.stock_quantity < v_group.total_qty THEN
      RAISE EXCEPTION 'Insufficient stock for "%". Available: %, Requested: %',
        v_prod.product_name, COALESCE(v_prod.stock_quantity::text, 'NULL'), v_group.total_qty
        USING ERRCODE = 'P0001';
    END IF;

    IF v_prod.price_inr IS NULL OR v_prod.price_inr <= 0 THEN
      RAISE EXCEPTION 'Invalid price configuration for product "%": price must be a positive number.', v_prod.product_name;
    END IF;

    v_unit_price := ROUND(v_prod.price_inr, 2);
    v_item_subtotal := ROUND(v_unit_price * v_group.total_qty, 2);
    v_calculated_total := ROUND(v_calculated_total + v_item_subtotal, 2);
  END LOOP;

  IF v_calculated_total <= 0 THEN
    RAISE EXCEPTION 'Calculated order total must be a positive amount.';
  END IF;

  v_attempts := 0;
  LOOP
    v_attempts := v_attempts + 1;
    v_order_code := 'SRX-' || TO_CHAR(NOW(), 'YYMMDD') || '-' || UPPER(SUBSTRING(REPLACE(gen_random_uuid()::text, '-', '') FROM 1 FOR 10));

    BEGIN
      INSERT INTO public.orders (
        id, order_code, customer_id, customer_name, customer_phone, customer_email,
        shipping_address, city, state, pincode,
        total_amount, active_total_amount, cancelled_amount, financial_reconciliation_status,
        payment_method, status
      ) VALUES (
        v_order_id, v_order_code, v_customer_id, TRIM(p_customer_name), TRIM(p_customer_phone), NULLIF(TRIM(p_customer_email), ''),
        TRIM(p_shipping_address), TRIM(p_city), TRIM(p_state), TRIM(p_pincode),
        v_calculated_total, v_calculated_total, 0.00, 'reconciled',
        'cod', 'placed'
      );
      EXIT;
    EXCEPTION
      WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint_name = CONSTRAINT_NAME;
        IF v_constraint_name IN ('orders_order_code_key', 'orders_code_key') THEN
          IF v_attempts >= 5 THEN
            RAISE EXCEPTION 'Failed to generate a unique order code after % attempts. Please try again.', v_attempts;
          END IF;
        ELSE
          RAISE;
        END IF;
    END;
  END LOOP;

  FOR v_group IN
    SELECT
      (item->>'product_id')::UUID AS prod_id,
      SUM((item->>'quantity')::INTEGER) AS total_qty
    FROM jsonb_array_elements(p_items) AS item
    GROUP BY (item->>'product_id')::UUID
    ORDER BY (item->>'product_id')::UUID
  LOOP
    SELECT
      p.id, p.product_name, p.price_inr, p.seller_shop_id, p.image_url,
      COALESCE(s.commission_rate, 10.0) AS commission_rate
    INTO v_prod
    FROM public.products p
    LEFT JOIN public.seller_shops s ON s.id = p.seller_shop_id
    WHERE p.id = v_group.prod_id;

    v_unit_price := ROUND(v_prod.price_inr, 2);
    v_item_subtotal := ROUND(v_unit_price * v_group.total_qty, 2);
    v_commission_rate := COALESCE(v_prod.commission_rate, 10.0);
    v_commission_amount := ROUND((v_item_subtotal * v_commission_rate / 100.0), 2);
    v_seller_payable := ROUND(v_item_subtotal - v_commission_amount, 2);
    v_order_item_id := gen_random_uuid();

    INSERT INTO public.order_items (
      id, order_id, product_id, seller_shop_id, product_name, price_inr, quantity,
      commission_rate, commission_amount, seller_payable_amount, image_url, item_status
    ) VALUES (
      v_order_item_id, v_order_id, v_prod.id, v_prod.seller_shop_id, v_prod.product_name, v_unit_price, v_group.total_qty,
      v_commission_rate, v_commission_amount, v_seller_payable, v_prod.image_url, 'placed'
    );

    INSERT INTO sarvex_internal.order_rpc_context (
      txid, backend_pid, operation, order_id, order_item_id, product_id, expected_stock_delta
    ) VALUES (
      txid_current(), pg_backend_pid(), 'place_order', v_order_id, v_order_item_id, v_prod.id, -v_group.total_qty
    );

    UPDATE public.products
    SET stock_quantity = stock_quantity - v_group.total_qty, updated_at = NOW()
    WHERE id = v_prod.id AND stock_quantity >= v_group.total_qty;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Insufficient stock during atomic checkout deduction for "%".', v_prod.product_name USING ERRCODE = 'P0001';
    END IF;

    DELETE FROM sarvex_internal.order_rpc_context
    WHERE txid = txid_current() AND backend_pid = pg_backend_pid()
      AND operation = 'place_order' AND order_id = v_order_id AND order_item_id = v_order_item_id;
  END LOOP;

  DELETE FROM public.cart_items WHERE owner_id = v_customer_id;

  v_result := jsonb_build_object(
    'success', true,
    'order_id', v_order_id,
    'order_code', v_order_code,
    'total_amount', v_calculated_total,
    'active_total_amount', v_calculated_total,
    'cancelled_amount', 0.00,
    'status', 'placed'
  );

  IF v_clean_key IS NOT NULL THEN
    INSERT INTO public.order_idempotency_keys (
      idempotency_key, customer_id, order_id, request_hash, response_payload, created_at
    ) VALUES (
      v_clean_key, v_customer_id, v_order_id, v_payload_hash, v_result, NOW()
    )
    ON CONFLICT (customer_id, idempotency_key)
    DO UPDATE SET
      order_id = EXCLUDED.order_id,
      request_hash = EXCLUDED.request_hash,
      response_payload = EXCLUDED.response_payload,
      created_at = NOW();
  END IF;

  RETURN v_result;
EXCEPTION WHEN OTHERS THEN
  DELETE FROM sarvex_internal.order_rpc_context
  WHERE txid = txid_current() AND backend_pid = pg_backend_pid() AND order_id = v_order_id;
  RAISE;
END;
$$;

ALTER FUNCTION public.place_sarvex_order(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, JSONB, TEXT) OWNER TO postgres;

-- 7b. Per-item atomic cancellation RPC (Customer/Seller placed|confirmed; Admin non-delivered/non-cancelled)
-- Canonical lock order: L1 orders -> L2 order_items -> L3 seller_shops -> L4 products
CREATE OR REPLACE FUNCTION public.cancel_sarvex_order_item(p_order_item_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
DECLARE
  v_ctx TEXT;
  v_caller_uid UUID;
  v_is_admin BOOLEAN := FALSE;
  v_order_id UUID;
  v_order RECORD;
  v_item RECORD;
  v_shop_owner_id UUID;
  v_shop_status TEXT;
  v_is_customer BOOLEAN := FALSE;
  v_is_seller BOOLEAN := FALSE;
  v_active_total NUMERIC(12,2) := 0;
  v_cancelled_total NUMERIC(12,2) := 0;
  v_final_order_status TEXT;
BEGIN
  IF NOT sarvex_internal.is_marketplace_writes_enabled() THEN
    RAISE EXCEPTION 'SARVEX MAINTENANCE MODE: Marketplace writes are currently frozen pending verification.'
      USING ERRCODE = '42501';
  END IF;

  v_ctx := sarvex_internal.resolve_caller_context();
  IF v_ctx IN ('SERVICE_ROLE', 'ANON', 'INVALID_CONTEXT', 'AUTH_ADMIN') THEN
    RAISE EXCEPTION 'Security Exception: Caller context "%" cannot execute cancel_sarvex_order_item.', v_ctx
      USING ERRCODE = '42501';
  END IF;

  v_is_admin := (v_ctx IN ('DBA_DIRECT', 'ADMIN_HUMAN'));
  v_caller_uid := auth.uid();

  IF NOT v_is_admin AND v_caller_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required to cancel an order item.' USING ERRCODE = '42501';
  END IF;

  IF p_order_item_id IS NULL THEN
    RAISE EXCEPTION 'Order item ID is required.' USING ERRCODE = '22023';
  END IF;

  SELECT order_id INTO v_order_id
  FROM public.order_items
  WHERE id = p_order_item_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order item not found.' USING ERRCODE = 'P0002';
  END IF;

  -- L1: Lock parent order FIRST
  SELECT id, order_code, customer_id, status, total_amount, financial_reconciliation_status
  INTO v_order
  FROM public.orders
  WHERE id = v_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Parent order not found.' USING ERRCODE = 'P0002';
  END IF;

  IF v_order.financial_reconciliation_status IS DISTINCT FROM 'reconciled' THEN
    RAISE EXCEPTION 'Quarantine Policy: Order % is flagged "%" and cannot be mutated until reconciled by database administration.',
      v_order.id, v_order.financial_reconciliation_status
      USING ERRCODE = '22023';
  END IF;

  -- L2: Lock all items of this order deterministically
  PERFORM 1 FROM public.order_items WHERE order_id = v_order.id ORDER BY id FOR UPDATE;

  SELECT id, order_id, product_id, seller_shop_id, price_inr, quantity, item_status
  INTO v_item
  FROM public.order_items
  WHERE id = p_order_item_id AND order_id = v_order.id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order item not found under locked parent order.' USING ERRCODE = '40001';
  END IF;

  -- L3: Lock associated seller shop FOR SHARE (when present)
  IF v_item.seller_shop_id IS NOT NULL THEN
    SELECT owner_id, approval_status
    INTO v_shop_owner_id, v_shop_status
    FROM public.seller_shops
    WHERE id = v_item.seller_shop_id
    ORDER BY id
    FOR SHARE;
  END IF;

  v_is_customer := (v_caller_uid IS NOT NULL AND v_order.customer_id = v_caller_uid);
  v_is_seller := (v_caller_uid IS NOT NULL AND v_shop_owner_id IS NOT NULL AND v_shop_owner_id = v_caller_uid AND v_shop_status = 'approved');

  IF NOT (v_is_admin OR v_is_customer OR v_is_seller) THEN
    RAISE EXCEPTION 'Unauthorized: You do not have permission to cancel this order item.' USING ERRCODE = '42501';
  END IF;

  -- Terminal checks (Rule 4: reject delivered & already-cancelled via cancel_sarvex_order_item with 22023)
  IF v_item.item_status IN ('delivered', 'cancelled') THEN
    RAISE EXCEPTION 'Order item "%" is already in terminal status "%" and cannot be cancelled.', v_item.id, v_item.item_status
      USING ERRCODE = '22023';
  END IF;

  IF NOT v_is_admin AND v_item.item_status NOT IN ('placed', 'confirmed') THEN
    RAISE EXCEPTION 'Order item in status "%" cannot be cancelled by customer or seller (allowed only in placed or confirmed).', v_item.item_status
      USING ERRCODE = '22023';
  END IF;

  -- L4: Restore stock via order_rpc_context if product exists
  IF v_item.product_id IS NOT NULL THEN
    PERFORM 1 FROM public.products WHERE id = v_item.product_id FOR NO KEY UPDATE;

    INSERT INTO sarvex_internal.order_rpc_context (
      txid, backend_pid, operation, order_id, order_item_id, product_id, expected_stock_delta
    ) VALUES (
      txid_current(), pg_backend_pid(), 'cancel_order_stock', v_order.id, v_item.id, v_item.product_id, v_item.quantity
    );

    UPDATE public.products
    SET stock_quantity = COALESCE(stock_quantity, 0) + v_item.quantity,
        updated_at = NOW()
    WHERE id = v_item.product_id;

    DELETE FROM sarvex_internal.order_rpc_context
    WHERE txid = txid_current() AND backend_pid = pg_backend_pid()
      AND operation = 'cancel_order_stock' AND order_id = v_order.id AND order_item_id = v_item.id;
  END IF;

  INSERT INTO sarvex_internal.order_rpc_context (
    txid, backend_pid, operation, order_id, order_item_id, product_id, expected_stock_delta
  ) VALUES (
    txid_current(), pg_backend_pid(), 'cancel_order_item', v_order.id, v_item.id, v_item.product_id, NULL
  );

  UPDATE public.order_items
  SET item_status = 'cancelled'
  WHERE id = v_item.id;

  DELETE FROM sarvex_internal.order_rpc_context
  WHERE txid = txid_current() AND backend_pid = pg_backend_pid()
    AND operation = 'cancel_order_item' AND order_id = v_order.id AND order_item_id = v_item.id;

  -- Recalculate Option A totals strictly preserving orders.total_amount
  SELECT
    ROUND(COALESCE(SUM(ROUND(ROUND(oi.price_inr, 2) * oi.quantity, 2)) FILTER (WHERE oi.item_status <> 'cancelled'), 0), 2),
    ROUND(COALESCE(SUM(ROUND(ROUND(oi.price_inr, 2) * oi.quantity, 2)) FILTER (WHERE oi.item_status = 'cancelled'), 0), 2)
  INTO v_active_total, v_cancelled_total
  FROM public.order_items oi
  WHERE oi.order_id = v_order.id;

  INSERT INTO sarvex_internal.order_rpc_context (
    txid, backend_pid, operation, order_id, order_item_id, product_id, expected_stock_delta
  ) VALUES (
    txid_current(), pg_backend_pid(), 'recalculate_order_totals', v_order.id, v_item.id, NULL, NULL
  );

  UPDATE public.orders
  SET active_total_amount = v_active_total,
      cancelled_amount = v_cancelled_total,
      updated_at = NOW()
  WHERE id = v_order.id;

  DELETE FROM sarvex_internal.order_rpc_context
  WHERE txid = txid_current() AND backend_pid = pg_backend_pid()
    AND operation = 'recalculate_order_totals' AND order_id = v_order.id;

  SELECT status INTO v_final_order_status FROM public.orders WHERE id = v_order.id;

  RETURN jsonb_build_object(
    'success', true,
    'order_id', v_order.id,
    'order_code', v_order.order_code,
    'order_item_id', v_item.id,
    'item_status', 'cancelled',
    'order_status', v_final_order_status,
    'total_amount', ROUND(v_order.total_amount, 2),
    'active_total_amount', v_active_total,
    'cancelled_amount', v_cancelled_total
  );
EXCEPTION WHEN OTHERS THEN
  DELETE FROM sarvex_internal.order_rpc_context
  WHERE txid = txid_current() AND backend_pid = pg_backend_pid()
    AND (order_id = v_order_id OR order_item_id = p_order_item_id);
  RAISE;
END;
$$;

ALTER FUNCTION public.cancel_sarvex_order_item(UUID) OWNER TO postgres;

-- 7c. Whole-order cancellation RPC updated for Option A, L1->L2->L3->L4, quarantine, and service_role exclusion
CREATE OR REPLACE FUNCTION public.cancel_sarvex_order(p_order_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
DECLARE
  v_ctx TEXT;
  v_caller_uid UUID;
  v_is_admin BOOLEAN := FALSE;
  v_order RECORD;
  v_item RECORD;
  v_blocked_count INTEGER := 0;
  v_delivered_count INTEGER := 0;
  v_active_total NUMERIC(12,2) := 0;
  v_cancelled_total NUMERIC(12,2) := 0;
BEGIN
  IF NOT sarvex_internal.is_marketplace_writes_enabled() THEN
    RAISE EXCEPTION 'SARVEX MAINTENANCE MODE: Marketplace writes are currently frozen pending verification.'
      USING ERRCODE = '42501';
  END IF;

  v_ctx := sarvex_internal.resolve_caller_context();
  IF v_ctx IN ('SERVICE_ROLE', 'ANON', 'INVALID_CONTEXT', 'AUTH_ADMIN') THEN
    RAISE EXCEPTION 'Security Exception: Caller context "%" cannot execute cancel_sarvex_order.', v_ctx
      USING ERRCODE = '42501';
  END IF;

  v_is_admin := (v_ctx IN ('DBA_DIRECT', 'ADMIN_HUMAN'));
  v_caller_uid := auth.uid();

  IF NOT v_is_admin AND v_caller_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required to cancel an order.' USING ERRCODE = '42501';
  END IF;

  IF p_order_id IS NULL THEN
    RAISE EXCEPTION 'Order ID is required.' USING ERRCODE = '22023';
  END IF;

  -- L1: Lock parent order FIRST
  SELECT id, order_code, customer_id, status, total_amount, active_total_amount, cancelled_amount, financial_reconciliation_status
  INTO v_order
  FROM public.orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found.' USING ERRCODE = 'P0002';
  END IF;

  IF v_order.customer_id IS DISTINCT FROM v_caller_uid AND NOT v_is_admin THEN
    RAISE EXCEPTION 'Unauthorized: You do not own this order.' USING ERRCODE = '42501';
  END IF;

  IF v_order.financial_reconciliation_status IS DISTINCT FROM 'reconciled' THEN
    RAISE EXCEPTION 'Quarantine Policy: Order % is quarantined and cannot be cancelled until DBA reconciliation.', v_order.id
      USING ERRCODE = '22023';
  END IF;

  -- L2: Lock all order_items deterministically
  PERFORM 1 FROM public.order_items WHERE order_id = p_order_id ORDER BY id FOR UPDATE;

  -- L3: Lock related seller_shops deterministically
  PERFORM 1
  FROM public.seller_shops s
  WHERE s.id IN (SELECT DISTINCT seller_shop_id FROM public.order_items WHERE order_id = p_order_id AND seller_shop_id IS NOT NULL)
  ORDER BY s.id
  FOR SHARE;

  IF v_order.status = 'cancelled' THEN
    RETURN jsonb_build_object(
      'success', true,
      'order_id', v_order.id,
      'order_code', v_order.order_code,
      'status', 'cancelled',
      'total_amount', ROUND(v_order.total_amount, 2),
      'active_total_amount', v_order.active_total_amount,
      'cancelled_amount', v_order.cancelled_amount
    );
  END IF;

  -- Terminal delivered check applies even to admins
  SELECT COUNT(*) INTO v_delivered_count
  FROM public.order_items
  WHERE order_id = v_order.id AND item_status = 'delivered';

  IF v_order.status = 'delivered' OR v_delivered_count > 0 THEN
    RAISE EXCEPTION 'Delivered orders or delivered items cannot be cancelled.' USING ERRCODE = '22023';
  END IF;

  IF NOT v_is_admin THEN
    SELECT COUNT(*) INTO v_blocked_count
    FROM public.order_items
    WHERE order_id = v_order.id
      AND item_status IN ('packed', 'shipped', 'out_for_delivery', 'delivered');

    IF v_blocked_count > 0 THEN
      RAISE EXCEPTION 'One or more items have already been packed or dispatched. Use per-item cancellation on remaining eligible items.'
        USING ERRCODE = '22023';
    END IF;
  END IF;

  -- L4: Lock products deterministically BEFORE loop
  PERFORM 1
  FROM public.products p
  WHERE p.id IN (
    SELECT DISTINCT product_id FROM public.order_items
    WHERE order_id = v_order.id AND item_status <> 'cancelled' AND product_id IS NOT NULL
  )
  ORDER BY p.id
  FOR NO KEY UPDATE;

  FOR v_item IN
    SELECT id, product_id, quantity, item_status
    FROM public.order_items
    WHERE order_id = v_order.id
      AND item_status <> 'cancelled'
    ORDER BY id
  LOOP
    IF v_item.product_id IS NOT NULL THEN
      INSERT INTO sarvex_internal.order_rpc_context (
        txid, backend_pid, operation, order_id, order_item_id, product_id, expected_stock_delta
      ) VALUES (
        txid_current(), pg_backend_pid(), 'cancel_order_stock', v_order.id, v_item.id, v_item.product_id, v_item.quantity
      );

      UPDATE public.products
      SET stock_quantity = COALESCE(stock_quantity, 0) + v_item.quantity,
          updated_at = NOW()
      WHERE id = v_item.product_id;

      DELETE FROM sarvex_internal.order_rpc_context
      WHERE txid = txid_current() AND backend_pid = pg_backend_pid()
        AND operation = 'cancel_order_stock' AND order_id = v_order.id AND order_item_id = v_item.id;
    END IF;

    INSERT INTO sarvex_internal.order_rpc_context (
      txid, backend_pid, operation, order_id, order_item_id, product_id, expected_stock_delta
    ) VALUES (
      txid_current(), pg_backend_pid(), 'cancel_order_item', v_order.id, v_item.id, v_item.product_id, NULL
    );

    UPDATE public.order_items
    SET item_status = 'cancelled'
    WHERE id = v_item.id;

    DELETE FROM sarvex_internal.order_rpc_context
    WHERE txid = txid_current() AND backend_pid = pg_backend_pid()
      AND operation = 'cancel_order_item' AND order_id = v_order.id AND order_item_id = v_item.id;
  END LOOP;

  SELECT
    ROUND(COALESCE(SUM(ROUND(ROUND(oi.price_inr, 2) * oi.quantity, 2)) FILTER (WHERE oi.item_status <> 'cancelled'), 0), 2),
    ROUND(COALESCE(SUM(ROUND(ROUND(oi.price_inr, 2) * oi.quantity, 2)) FILTER (WHERE oi.item_status = 'cancelled'), 0), 2)
  INTO v_active_total, v_cancelled_total
  FROM public.order_items oi
  WHERE oi.order_id = v_order.id;

  INSERT INTO sarvex_internal.order_rpc_context (
    txid, backend_pid, operation, order_id, order_item_id, product_id, expected_stock_delta
  ) VALUES (
    txid_current(), pg_backend_pid(), 'recalculate_order_totals', v_order.id, v_order.id, NULL, NULL
  );

  UPDATE public.orders
  SET status = 'cancelled',
      active_total_amount = v_active_total,
      cancelled_amount = v_cancelled_total,
      updated_at = NOW()
  WHERE id = v_order.id;

  DELETE FROM sarvex_internal.order_rpc_context
  WHERE txid = txid_current() AND backend_pid = pg_backend_pid()
    AND operation = 'recalculate_order_totals' AND order_id = v_order.id;

  RETURN jsonb_build_object(
    'success', true,
    'order_id', v_order.id,
    'order_code', v_order.order_code,
    'status', 'cancelled',
    'total_amount', ROUND(v_order.total_amount, 2),
    'active_total_amount', v_active_total,
    'cancelled_amount', v_cancelled_total
  );
EXCEPTION WHEN OTHERS THEN
  DELETE FROM sarvex_internal.order_rpc_context
  WHERE txid = txid_current() AND backend_pid = pg_backend_pid() AND order_id = p_order_id;
  RAISE;
END;
$$;

ALTER FUNCTION public.cancel_sarvex_order(UUID) OWNER TO postgres;

-- 7d. Batch order item status fulfillment RPC (L1 -> L2 -> L3, all-or-nothing batch validation)
CREATE OR REPLACE FUNCTION public.update_sarvex_order_items_status(
  p_item_ids UUID[],
  p_next_status TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
DECLARE
  v_ctx TEXT;
  v_caller_uid UUID;
  v_is_admin BOOLEAN := FALSE;
  v_item_ids UUID[];
  v_found_count INTEGER;
  v_locked_order_ids UUID[];
  v_item RECORD;
  v_updated_ids UUID[] := ARRAY[]::uuid[];
  v_noop_count INTEGER := 0;
BEGIN
  IF NOT sarvex_internal.is_marketplace_writes_enabled() THEN
    RAISE EXCEPTION 'SARVEX MAINTENANCE MODE: Marketplace writes are currently frozen pending verification.'
      USING ERRCODE = '42501';
  END IF;

  v_ctx := sarvex_internal.resolve_caller_context();
  IF v_ctx IN ('SERVICE_ROLE', 'ANON', 'INVALID_CONTEXT', 'AUTH_ADMIN') THEN
    RAISE EXCEPTION 'Security Exception: Caller context "%" cannot execute update_sarvex_order_items_status.', v_ctx
      USING ERRCODE = '42501';
  END IF;

  v_is_admin := (v_ctx IN ('DBA_DIRECT', 'ADMIN_HUMAN'));
  v_caller_uid := auth.uid();

  IF NOT v_is_admin AND v_caller_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required to update order item status.' USING ERRCODE = '42501';
  END IF;

  IF p_item_ids IS NULL OR COALESCE(array_length(p_item_ids, 1), 0) = 0 OR array_length(p_item_ids, 1) > 100 THEN
    RAISE EXCEPTION 'p_item_ids must contain between 1 and 100 non-null UUIDs.' USING ERRCODE = '22023';
  END IF;

  IF EXISTS (SELECT 1 FROM unnest(p_item_ids) AS x WHERE x IS NULL) THEN
    RAISE EXCEPTION 'p_item_ids cannot contain NULL entries.' USING ERRCODE = '22023';
  END IF;

  IF p_next_status IS NULL OR p_next_status NOT IN ('placed', 'confirmed', 'packed', 'shipped', 'out_for_delivery', 'delivered') THEN
    RAISE EXCEPTION 'Invalid target status "%": cancellation must use cancel_sarvex_order_item RPC.', COALESCE(p_next_status, 'NULL')
      USING ERRCODE = '22023';
  END IF;

  SELECT array_agg(DISTINCT x ORDER BY x) INTO v_item_ids
  FROM unnest(p_item_ids) AS x;

  -- Unlocked existence check before lock acquisition
  SELECT COUNT(*) INTO v_found_count
  FROM public.order_items
  WHERE id = ANY(v_item_ids);

  IF v_found_count IS DISTINCT FROM array_length(v_item_ids, 1) THEN
    RAISE EXCEPTION 'One or more order items were not found.' USING ERRCODE = 'P0002';
  END IF;

  -- L1: Lock distinct parent orders in ascending UUID order
  v_locked_order_ids := ARRAY[]::uuid[];
  FOR v_item IN
    SELECT DISTINCT oi.order_id
    FROM public.order_items oi
    WHERE oi.id = ANY(v_item_ids)
    ORDER BY oi.order_id
  LOOP
    PERFORM 1 FROM public.orders WHERE id = v_item.order_id FOR UPDATE;
    v_locked_order_ids := array_append(v_locked_order_ids, v_item.order_id);
  END LOOP;

  -- Ensure every parent order is reconciled (not quarantined)
  IF EXISTS (
    SELECT 1 FROM public.orders o
    WHERE o.id = ANY(v_locked_order_ids)
      AND o.financial_reconciliation_status IS DISTINCT FROM 'reconciled'
  ) THEN
    RAISE EXCEPTION 'Quarantine Policy: Batch touches quarantined order requiring DBA reconciliation.'
      USING ERRCODE = '22023';
  END IF;

  -- L2: Lock all requested order_items in deterministic order and verify parent set
  PERFORM 1 FROM public.order_items WHERE id = ANY(v_item_ids) ORDER BY id FOR UPDATE;

  IF EXISTS (
    SELECT 1 FROM public.order_items oi
    WHERE oi.id = ANY(v_item_ids) AND NOT (oi.order_id = ANY(v_locked_order_ids))
  ) THEN
    RAISE EXCEPTION 'Concurrent order_id modification detected; retry transaction.' USING ERRCODE = '40001';
  END IF;

  -- L3: Lock distinct seller_shops FOR SHARE
  PERFORM 1
  FROM public.seller_shops s
  WHERE s.id IN (SELECT DISTINCT oi.seller_shop_id FROM public.order_items oi WHERE oi.id = ANY(v_item_ids) AND oi.seller_shop_id IS NOT NULL)
  ORDER BY s.id
  FOR SHARE;

  -- Pre-validate EVERY item in batch BEFORE performing any mutation (reject entire batch on first violation)
  FOR v_item IN
    SELECT oi.id, oi.order_id, oi.seller_shop_id, oi.item_status, s.owner_id AS shop_owner_id, s.approval_status AS shop_status
    FROM public.order_items oi
    LEFT JOIN public.seller_shops s ON s.id = oi.seller_shop_id
    WHERE oi.id = ANY(v_item_ids)
    ORDER BY oi.id
  LOOP
    -- Terminal states reject entire batch with 22023 even when p_next_status matches terminal status
    IF v_item.item_status IN ('delivered', 'cancelled') THEN
      RAISE EXCEPTION 'Batch update rejected: order item % is in immutable terminal status "%".', v_item.id, v_item.item_status
        USING ERRCODE = '22023';
    END IF;

    IF NOT v_is_admin THEN
      IF v_item.shop_owner_id IS DISTINCT FROM v_caller_uid OR v_item.shop_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'Unauthorized: You do not own an approved shop for order item %.', v_item.id
          USING ERRCODE = '42501';
      END IF;
    END IF;

    IF v_item.item_status = p_next_status THEN
      -- Active non-terminal identical status -> idempotent no-op
      NULL;
    ELSIF v_is_admin THEN
      IF NOT (
        (v_item.item_status = 'placed' AND p_next_status IN ('confirmed', 'packed', 'shipped', 'out_for_delivery', 'delivered'))
        OR (v_item.item_status = 'confirmed' AND p_next_status IN ('packed', 'shipped', 'out_for_delivery', 'delivered'))
        OR (v_item.item_status = 'packed' AND p_next_status IN ('shipped', 'out_for_delivery', 'delivered'))
        OR (v_item.item_status = 'shipped' AND p_next_status IN ('out_for_delivery', 'delivered'))
        OR (v_item.item_status = 'out_for_delivery' AND p_next_status = 'delivered')
      ) THEN
        RAISE EXCEPTION 'Invalid admin transition on item % from "%" to "%".', v_item.id, v_item.item_status, p_next_status
          USING ERRCODE = '22023';
      END IF;
    ELSE
      IF NOT (
        (v_item.item_status = 'placed' AND p_next_status = 'confirmed')
        OR (v_item.item_status = 'confirmed' AND p_next_status = 'packed')
        OR (v_item.item_status = 'packed' AND p_next_status = 'shipped')
      ) THEN
        RAISE EXCEPTION 'Invalid seller fulfillment transition on item % from "%" to "%": strictly placed->confirmed->packed->shipped.',
          v_item.id, v_item.item_status, p_next_status
          USING ERRCODE = '22023';
      END IF;
    END IF;
  END LOOP;

  -- Perform updates (skip active no-op items)
  FOR v_item IN
    SELECT id, order_id, product_id, item_status
    FROM public.order_items
    WHERE id = ANY(v_item_ids)
    ORDER BY id
  LOOP
    IF v_item.item_status = p_next_status THEN
      v_noop_count := v_noop_count + 1;
      CONTINUE;
    END IF;

    INSERT INTO sarvex_internal.order_rpc_context (
      txid, backend_pid, operation, order_id, order_item_id, product_id, expected_stock_delta
    ) VALUES (
      txid_current(), pg_backend_pid(), 'update_item_status', v_item.order_id, v_item.id, v_item.product_id, NULL
    );

    UPDATE public.order_items
    SET item_status = p_next_status
    WHERE id = v_item.id;

    DELETE FROM sarvex_internal.order_rpc_context
    WHERE txid = txid_current() AND backend_pid = pg_backend_pid()
      AND operation = 'update_item_status' AND order_id = v_item.order_id AND order_item_id = v_item.id;

    v_updated_ids := array_append(v_updated_ids, v_item.id);
  END LOOP;

  RETURN jsonb_build_object(
    'success', true,
    'status', p_next_status,
    'updated_count', COALESCE(array_length(v_updated_ids, 1), 0),
    'noop_count', v_noop_count,
    'updated_ids', to_jsonb(v_updated_ids)
  );
EXCEPTION WHEN OTHERS THEN
  DELETE FROM sarvex_internal.order_rpc_context
  WHERE txid = txid_current() AND backend_pid = pg_backend_pid() AND operation = 'update_item_status';
  RAISE;
END;
$$;

ALTER FUNCTION public.update_sarvex_order_items_status(UUID[], TEXT) OWNER TO postgres;

-- ============================================================================
-- 8. STRICT PRIVILEGE REVOCATIONS & GRANTS (CLOSES V4 ACL DRIFT & service_role)
-- ============================================================================

-- Function grants (revoke service_role on transactional marketplace RPCs)
REVOKE ALL ON FUNCTION public.place_sarvex_order(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, JSONB) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.place_sarvex_order(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, JSONB) TO authenticated;

REVOKE ALL ON FUNCTION public.place_sarvex_order(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, JSONB, TEXT) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.place_sarvex_order(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, JSONB, TEXT) TO authenticated;

REVOKE ALL ON FUNCTION public.cancel_sarvex_order(UUID) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.cancel_sarvex_order(UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.cancel_sarvex_order_item(UUID) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.cancel_sarvex_order_item(UUID) TO authenticated;

REVOKE ALL ON FUNCTION public.update_sarvex_order_items_status(UUID[], TEXT) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.update_sarvex_order_items_status(UUID[], TEXT) TO authenticated;

REVOKE ALL ON FUNCTION public.is_sarvex_admin() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_sarvex_admin() TO anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.prevent_referenced_product_delete() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.prevent_referenced_shop_delete() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.protect_orders_option_a() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.trg_05_lock_product_for_review() FROM PUBLIC, anon, authenticated, service_role;

-- Table grants: REVOKE ALL before exact least-privilege GRANTs to eliminate V3->V4 ACL drift
REVOKE ALL ON TABLE public.sarvex_admin_allowlist FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.sarvex_admin_allowlist TO authenticated, service_role;

REVOKE ALL ON TABLE public.wishlist_items FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT, DELETE ON TABLE public.wishlist_items TO authenticated;

REVOKE ALL ON TABLE public.orders FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.orders TO authenticated;

REVOKE ALL ON TABLE public.order_items FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.order_items TO authenticated;

REVOKE ALL ON TABLE public.products FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.products TO anon, authenticated;
GRANT INSERT, UPDATE ON TABLE public.products TO authenticated;

REVOKE ALL ON TABLE public.seller_shops FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT, UPDATE ON TABLE public.seller_shops TO authenticated;

REVOKE ALL ON TABLE public.customer_profiles FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT, UPDATE ON TABLE public.customer_profiles TO authenticated;
GRANT SELECT ON TABLE public.customer_profiles TO service_role;

REVOKE ALL ON TABLE public.cart_items FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.cart_items TO authenticated;

REVOKE ALL ON TABLE public.order_idempotency_keys FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.order_idempotency_keys TO authenticated;

REVOKE ALL ON TABLE public.reviews FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.reviews TO anon, authenticated;
GRANT INSERT, UPDATE, DELETE ON TABLE public.reviews TO authenticated;

REVOKE ALL ON TABLE public.review_helpful_votes FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.review_helpful_votes TO authenticated;

REVOKE ALL ON TABLE public.categories FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.categories TO anon, authenticated;
GRANT INSERT, UPDATE, DELETE ON TABLE public.categories TO authenticated;

REVOKE ALL ON TABLE public.customer_addresses FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.customer_addresses TO authenticated;

REVOKE ALL ON TABLE public.banners FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.banners TO anon, authenticated;
GRANT INSERT, UPDATE, DELETE ON TABLE public.banners TO authenticated;

REVOKE ALL ON TABLE public.seller_payouts FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.seller_payouts TO authenticated;

REVOKE ALL ON TABLE public.admin_audit_logs FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.admin_audit_logs TO authenticated;

COMMIT;
