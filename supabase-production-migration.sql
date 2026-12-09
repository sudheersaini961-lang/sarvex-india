-- ============================================================================
-- SARVEX INDIA: HARDENED PRODUCTION SUPABASE MIGRATION & SECURITY HARBOR (V4)
-- Fully Idempotent script: Safe to execute repeatedly on existing databases.
-- Preserves existing tables & data: customer_profiles, seller_shops, products, cart_items
-- ============================================================================

BEGIN;

-- 1. EXTENSIONS
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- ============================================================================
-- 2. EXACT CATALOG-DEFINITION VERIFICATION: HARDENED POLICY HARBOR (SEC-02)
-- Verifies exact catalog attributes: schemaname, tablename, policyname, cmd,
-- roles, permissive status, qual (USING), and with_check expressions.
-- Unknown or mismatched PERMISSIVE policies (including generic legacy templates)
-- will immediately abort migration with error 42501 to prevent RLS bypass.
-- RESTRICTIVE policies are preserved unconditionally.
-- ============================================================================
DO $$
DECLARE
  pol RECORD;
  v_is_approved boolean;
  v_can_manage_storage boolean := false;
  v_storage_owner text;
  -- Canonical anchored sub-patterns supporting both raw calls and PostgreSQL scalar-subquery optimization forms
  v_uid CONSTANT text := '(?:\(\s*select\s+(?:auth\.)?uid\(\)(?:\s+as\s+[a-z_][a-z0-9_]*)?\s*\)|\(?(?:auth\.)?uid\(\)\)?)';
  v_admin CONSTANT text := '(?:\(\s*select\s+(?:public\.)?is_sarvex_admin\(\)(?:\s+as\s+[a-z_][a-z0-9_]*)?\s*\)|\(?(?:public\.)?is_sarvex_admin\(\)\)?)';
  v_uid_nn CONSTANT text := '\(?\s*' || v_uid || '\s+is\s+not\s+null\s*\)?';
  v_eq_owner_uid CONSTANT text := '(?:\(?\s*' || v_uid || '\s*=\s*(?:[a-z_][a-z0-9_]*\.)?owner_id\s*\)?|\(?\s*(?:[a-z_][a-z0-9_]*\.)?owner_id\s*=\s*' || v_uid || '\s*\)?)';
  v_eq_cust_uid CONSTANT text := '(?:\(?\s*' || v_uid || '\s*=\s*(?:[a-z_][a-z0-9_]*\.)?customer_id\s*\)?|\(?\s*(?:[a-z_][a-z0-9_]*\.)?customer_id\s*=\s*' || v_uid || '\s*\)?)';
  v_eq_user_uid CONSTANT text := '(?:\(?\s*' || v_uid || '\s*=\s*(?:[a-z_][a-z0-9_]*\.)?user_id\s*\)?|\(?\s*(?:[a-z_][a-z0-9_]*\.)?user_id\s*=\s*' || v_uid || '\s*\)?)';
  v_seller_owner CONSTANT text := '\(?\s*(?:public\.)?is_seller_shop_owner\(\s*(?:[a-z_][a-z0-9_]*\.)?seller_shop_id\s*\)\s*\)?';
  v_approved_shop CONSTANT text := '\(?\s*(?:public\.)?is_approved_seller_shop\(\s*(?:[a-z_][a-z0-9_]*\.)?seller_shop_id\s*\)\s*\)?';
  v_order_customer CONSTANT text := '\(?\s*(?:public\.)?is_order_customer\(\s*(?:[a-z_][a-z0-9_]*\.)?order_id\s*\)\s*\)?';
  v_payout_owner CONSTANT text := '\(?\s*(?:public\.)?is_payout_shop_owner\(\s*(?:[a-z_][a-z0-9_]*\.)?seller_shop_id\s*\)\s*\)?';
  v_legacy_uid_only CONSTANT text := '^\s*\(?\s*\(\s*select\s+(?:auth\.)?uid\(\)(?:\s+as\s+[a-z_][a-z0-9_]*)?\s*\)\s+is\s+not\s+null\s*\)?\s*$';
  v_legacy_owner_eq CONSTANT text := '^\s*\(?\s*owner_id\s*=\s*\(\s*select\s+(?:auth\.)?uid\(\)(?:\s+as\s+[a-z_][a-z0-9_]*)?\s*\)\s*\)?\s*$';
BEGIN
  SELECT
    (
      pg_catalog.pg_get_userbyid(c.relowner) = current_user
      OR pg_catalog.pg_has_role(current_user, c.relowner, 'MEMBER')
      OR EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = current_user AND rolsuper)
    ),
    pg_catalog.pg_get_userbyid(c.relowner)
  INTO v_can_manage_storage, v_storage_owner
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'storage'
    AND c.relname = 'objects';

  v_can_manage_storage := COALESCE(v_can_manage_storage, false);

  -- Exact audited pre-drop list for the 16 SARVEX starter-schema policies only.
  -- Matches strictly by schemaname, tablename, policyname, cmd, target_role, permissive='PERMISSIVE', qual, and with_check.
  -- Altered, tampered, RESTRICTIVE, or unknown policies will NOT match here and are evaluated fail-closed below.
  CREATE TEMP TABLE IF NOT EXISTS sarvex_legacy_policy_specs (
    schemaname text NOT NULL,
    tablename text NOT NULL,
    policyname text NOT NULL,
    cmd text NOT NULL,
    target_role text NOT NULL,
    permissive text NOT NULL DEFAULT 'PERMISSIVE',
    qual_pattern text,
    with_check_pattern text
  ) ON COMMIT DROP;

  TRUNCATE sarvex_legacy_policy_specs;

  INSERT INTO sarvex_legacy_policy_specs
    (schemaname, tablename, policyname, cmd, target_role, permissive, qual_pattern, with_check_pattern)
  VALUES
    ('public', 'customer_profiles', 'customer_profiles_create_policy', 'INSERT', 'public', 'PERMISSIVE', NULL, v_legacy_uid_only),
    ('public', 'customer_profiles', 'customer_profiles_delete_policy', 'DELETE', 'public', 'PERMISSIVE', v_legacy_owner_eq, NULL),
    ('public', 'customer_profiles', 'customer_profiles_read_policy',   'SELECT', 'public', 'PERMISSIVE', v_legacy_owner_eq, NULL),
    ('public', 'customer_profiles', 'customer_profiles_update_policy', 'UPDATE', 'public', 'PERMISSIVE', v_legacy_owner_eq, v_legacy_owner_eq),
    ('public', 'seller_shops',      'seller_shops_create_policy',      'INSERT', 'public', 'PERMISSIVE', NULL, v_legacy_uid_only),
    ('public', 'seller_shops',      'seller_shops_delete_policy',      'DELETE', 'public', 'PERMISSIVE', v_legacy_owner_eq, NULL),
    ('public', 'seller_shops',      'seller_shops_read_policy',        'SELECT', 'public', 'PERMISSIVE', v_legacy_owner_eq, NULL),
    ('public', 'seller_shops',      'seller_shops_update_policy',      'UPDATE', 'public', 'PERMISSIVE', v_legacy_owner_eq, v_legacy_owner_eq),
    ('public', 'products',          'products_create_policy',          'INSERT', 'public', 'PERMISSIVE', NULL, v_legacy_uid_only),
    ('public', 'products',          'products_delete_policy',          'DELETE', 'public', 'PERMISSIVE', v_legacy_uid_only, NULL),
    ('public', 'products',          'products_read_policy',            'SELECT', 'public', 'PERMISSIVE', v_legacy_uid_only, NULL),
    ('public', 'products',          'products_update_policy',          'UPDATE', 'public', 'PERMISSIVE', v_legacy_uid_only, v_legacy_uid_only),
    ('public', 'cart_items',        'cart_items_create_policy',        'INSERT', 'public', 'PERMISSIVE', NULL, v_legacy_uid_only),
    ('public', 'cart_items',        'cart_items_delete_policy',        'DELETE', 'public', 'PERMISSIVE', v_legacy_owner_eq, NULL),
    ('public', 'cart_items',        'cart_items_read_policy',          'SELECT', 'public', 'PERMISSIVE', v_legacy_owner_eq, NULL),
    ('public', 'cart_items',        'cart_items_update_policy',        'UPDATE', 'public', 'PERMISSIVE', v_legacy_owner_eq, v_legacy_owner_eq);

  FOR pol IN (
    SELECT p.schemaname, p.tablename, p.policyname
    FROM pg_policies p
    JOIN sarvex_legacy_policy_specs l
      ON l.schemaname = p.schemaname
     AND l.tablename = p.tablename
     AND l.policyname = p.policyname
     AND l.cmd = p.cmd
     AND l.permissive = p.permissive
     AND p.roles::text[] = ARRAY[l.target_role]
     AND (
       (l.qual_pattern IS NULL AND p.qual IS NULL) OR
       (l.qual_pattern IS NOT NULL AND p.qual IS NOT NULL AND p.qual ~* l.qual_pattern)
     )
     AND (
       (l.with_check_pattern IS NULL AND p.with_check IS NULL) OR
       (l.with_check_pattern IS NOT NULL AND p.with_check IS NOT NULL AND p.with_check ~* l.with_check_pattern)
     )
    WHERE p.schemaname = 'public'
      AND p.tablename IN ('customer_profiles', 'seller_shops', 'products', 'cart_items')
  ) LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I.%I', pol.policyname, pol.schemaname, pol.tablename);
    RAISE NOTICE 'Dropped verified audited starter-schema legacy policy "%" on %.% before hardening', pol.policyname, pol.schemaname, pol.tablename;
  END LOOP;

  -- Temporary table defining exact specifications for all approved managed SARVEX policies
  CREATE TEMP TABLE IF NOT EXISTS sarvex_approved_policy_specs (
    schemaname text NOT NULL,
    tablename text NOT NULL,
    policyname text NOT NULL,
    cmd text NOT NULL,
    target_role text NOT NULL,
    permissive text NOT NULL DEFAULT 'PERMISSIVE',
    qual_pattern text,
    with_check_pattern text
  ) ON COMMIT DROP;

  TRUNCATE sarvex_approved_policy_specs;

  INSERT INTO sarvex_approved_policy_specs 
    (schemaname, tablename, policyname, cmd, target_role, permissive, qual_pattern, with_check_pattern)
  VALUES
    -- customer_profiles
    ('public', 'customer_profiles', 'Users view own profile or admin', 'SELECT', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_eq_owner_uid || '\s+or\s+' || v_admin || '[\s\(\)]*$', NULL),
    ('public', 'customer_profiles', 'Users can create their own profile', 'INSERT', 'public', 'PERMISSIVE', 
     NULL, '^[\s\(\)]*' || v_eq_owner_uid || '\s+and\s+\(?\s*\(?\s*account_role\s+is\s+null\s*\)?\s+or\s+\(?\s*account_role\s*=\s*''customer''(?:::text)?\s*\)?\s+or\s+' || v_admin || '[\s\(\)]*$'),
    ('public', 'customer_profiles', 'Users can update their own profile details', 'UPDATE', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_eq_owner_uid || '\s+or\s+' || v_admin || '[\s\(\)]*$', 
     '^[\s\(\)]*' || v_eq_owner_uid || '\s+or\s+' || v_admin || '[\s\(\)]*$'),

    -- seller_shops
    ('public', 'seller_shops', 'Sellers and Admins view seller shops', 'SELECT', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_uid_nn || '\s+and\s+' || v_eq_owner_uid || '[\s\(\)]*\s+or\s+' || v_admin || '[\s\(\)]*$', NULL),
    ('public', 'seller_shops', 'Authenticated users can register a shop', 'INSERT', 'public', 'PERMISSIVE', 
     NULL, '^[\s\(\)]*\(?\s*approval_status\s*=\s*''pending''(?:::text)?\s*\)?\s+and\s+' || v_eq_owner_uid || '[\s\(\)]*$'),
    ('public', 'seller_shops', 'Sellers can update their own shop details', 'UPDATE', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_eq_owner_uid || '\s+or\s+' || v_admin || '[\s\(\)]*$', 
     '^[\s\(\)]*' || v_eq_owner_uid || '\s+or\s+' || v_admin || '[\s\(\)]*$'),
    ('public', 'seller_shops', 'Public can view approved seller shops', 'SELECT', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*\(?\s*approval_status\s*=\s*''approved''(?:::text)?\s*\)?[\s\(\)]*$', NULL),

    -- products
    ('public', 'products', 'Public can view products from approved shops', 'SELECT', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*(?:' || v_approved_shop || '|\(?\s*EXISTS\s*\(\s*SELECT\s+1\s+FROM\s+(?:public\.)?seller_shops(?:\s+[a-z_][a-z0-9_]*)?\s+WHERE\s+\(?\s*(?:\(?\s*(?:(?:[a-z_][a-z0-9_]*\.)?id\s*=\s*(?:products\.)?seller_shop_id|(?:products\.)?seller_shop_id\s*=\s*(?:[a-z_][a-z0-9_]*\.)?id)\s*\)?\s+AND\s+\(?\s*(?:[a-z_][a-z0-9_]*\.)?approval_status\s*=\s*''approved''(?:::text)?\s*\)?|\(?\s*(?:[a-z_][a-z0-9_]*\.)?approval_status\s*=\s*''approved''(?:::text)?\s*\)?\s+AND\s+\(?\s*(?:(?:[a-z_][a-z0-9_]*\.)?id\s*=\s*(?:products\.)?seller_shop_id|(?:products\.)?seller_shop_id\s*=\s*(?:[a-z_][a-z0-9_]*\.)?id)\s*\)?)\s*\)?\s*\)\s*\)?)\s+or\s+' || v_seller_owner || '\s+or\s+' || v_admin || '[\s\(\)]*$', NULL),
    ('public', 'products', 'Sellers can add products to their own shop', 'INSERT', 'public', 'PERMISSIVE', 
     NULL, '^[\s\(\)]*' || v_seller_owner || '\s+or\s+' || v_admin || '[\s\(\)]*$'),
    ('public', 'products', 'Sellers can update products in their own shop', 'UPDATE', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_seller_owner || '\s+or\s+' || v_admin || '[\s\(\)]*$', 
     '^[\s\(\)]*' || v_seller_owner || '\s+or\s+' || v_admin || '[\s\(\)]*$'),
    ('public', 'products', 'Sellers can delete products from their own shop', 'DELETE', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_seller_owner || '\s+or\s+' || v_admin || '[\s\(\)]*$', NULL),

    -- cart_items
    ('public', 'cart_items', 'Users can view only their own cart items', 'SELECT', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_eq_owner_uid || '[\s\(\)]*$', NULL),
    ('public', 'cart_items', 'Users can insert into their own cart', 'INSERT', 'public', 'PERMISSIVE', 
     NULL, '^[\s\(\)]*' || v_eq_owner_uid || '[\s\(\)]*$'),
    ('public', 'cart_items', 'Users can update their own cart items', 'UPDATE', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_eq_owner_uid || '[\s\(\)]*$', 
     '^[\s\(\)]*' || v_eq_owner_uid || '[\s\(\)]*$'),
    ('public', 'cart_items', 'Users can delete their own cart items', 'DELETE', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_eq_owner_uid || '[\s\(\)]*$', NULL),

    -- orders
    ('public', 'orders', 'Customers and Admins view relevant orders', 'SELECT', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_uid_nn || '\s+and\s+' || v_eq_cust_uid || '[\s\(\)]*(?:\s+or\s+\(?\s*(?:public\.)?order_has_seller_item\(\s*id\s*\)\s*\)?)?\s+or\s+' || v_admin || '[\s\(\)]*$', NULL),
    ('public', 'orders', 'Customers and Sellers view relevant orders', 'SELECT', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_uid_nn || '\s+and\s+' || v_eq_cust_uid || '[\s\(\)]*\s+or\s+(?:\(?\s*(?:public\.)?is_seller_shop_owner\(\s*(?:[a-z_][a-z0-9_]*\.)?[a-z_][a-z0-9_]*\s*\)\s*\)?|\(?\s*(?:public\.)?order_has_seller_item\(\s*id\s*\)\s*\)?)\s+or\s+' || v_admin || '[\s\(\)]*$', NULL),
    ('public', 'orders', 'Only admins or trusted procedures create orders', 'INSERT', 'public', 'PERMISSIVE', 
     NULL, '^[\s\(\)]*' || v_admin || '[\s\(\)]*$'),
    ('public', 'orders', 'Customers insert their own orders', 'INSERT', 'public', 'PERMISSIVE', 
     NULL, '^[\s\(\)]*' || v_eq_cust_uid || '[\s\(\)]*$'),
    ('public', 'orders', 'Only Admins can update global order status', 'UPDATE', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$', 
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$'),

    -- order_items
    ('public', 'order_items', 'View order items', 'SELECT', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_uid_nn || '\s+and\s+' || v_order_customer || '[\s\(\)]*\s+or\s+' || v_seller_owner || '\s+or\s+' || v_admin || '[\s\(\)]*$', NULL),
    ('public', 'order_items', 'Only admins or trusted procedures insert order items', 'INSERT', 'public', 'PERMISSIVE', 
     NULL, '^[\s\(\)]*' || v_admin || '[\s\(\)]*$'),
    ('public', 'order_items', 'Customers insert order items for their own orders', 'INSERT', 'public', 'PERMISSIVE', 
     NULL, '^[\s\(\)]*' || v_order_customer || '[\s\(\)]*$'),
    ('public', 'order_items', 'Sellers can update only their own order items status', 'UPDATE', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_seller_owner || '\s+or\s+' || v_admin || '[\s\(\)]*$', 
     '^[\s\(\)]*' || v_seller_owner || '\s+or\s+' || v_admin || '[\s\(\)]*$'),

    -- reviews
    ('public', 'reviews', 'Public can view all reviews', 'SELECT', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*true[\s\(\)]*$', NULL),
    ('public', 'reviews', 'Verified buyers can submit reviews', 'INSERT', 'public', 'PERMISSIVE', 
     NULL, '^[\s\(\)]*' || v_uid_nn || '\s+and\s+' || v_eq_cust_uid || '[\s\(\)]*$'),
    ('public', 'reviews', 'Customers can update their own reviews', 'UPDATE', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_eq_cust_uid || '\s+or\s+' || v_admin || '[\s\(\)]*$', 
     '^[\s\(\)]*' || v_eq_cust_uid || '\s+or\s+' || v_admin || '[\s\(\)]*$'),
    ('public', 'reviews', 'Customers can delete their own reviews', 'DELETE', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_eq_cust_uid || '\s+or\s+' || v_admin || '[\s\(\)]*$', NULL),

    -- review_helpful_votes
    ('public', 'review_helpful_votes', 'Users view own review votes', 'SELECT', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_eq_user_uid || '\s+or\s+' || v_admin || '[\s\(\)]*$', NULL),
    ('public', 'review_helpful_votes', 'Only admins or trusted procedures insert review votes', 'INSERT', 'public', 'PERMISSIVE', 
     NULL, '^[\s\(\)]*' || v_admin || '[\s\(\)]*$'),
    ('public', 'review_helpful_votes', 'Users can insert their own review vote', 'INSERT', 'public', 'PERMISSIVE', 
     NULL, '^[\s\(\)]*' || v_eq_user_uid || '[\s\(\)]*$'),
    ('public', 'review_helpful_votes', 'Only admins manage review votes', 'UPDATE', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$', 
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$'),
    ('public', 'review_helpful_votes', 'Only admins delete review votes', 'DELETE', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$', NULL),

    -- wishlist_items
    ('public', 'wishlist_items', 'Users can manage their own wishlist', 'ALL', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_eq_owner_uid || '[\s\(\)]*$', 
     '^[\s\(\)]*' || v_eq_owner_uid || '[\s\(\)]*$'),

    -- categories
    ('public', 'categories', 'Public read categories', 'SELECT', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*true[\s\(\)]*$', NULL),
    ('public', 'categories', 'Admins manage categories', 'ALL', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$', 
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$'),
    ('public', 'categories', 'Admins insert categories', 'INSERT', 'public', 'PERMISSIVE',
     NULL, '^[\s\(\)]*' || v_admin || '[\s\(\)]*$'),
    ('public', 'categories', 'Admins update categories', 'UPDATE', 'public', 'PERMISSIVE',
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$',
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$'),
    ('public', 'categories', 'Admins delete categories', 'DELETE', 'public', 'PERMISSIVE',
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$', NULL),

    -- sarvex_admin_allowlist
    ('public', 'sarvex_admin_allowlist', 'Only admins view admin allowlist', 'SELECT', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$', NULL),
    ('public', 'sarvex_admin_allowlist', 'Only admins manage admin allowlist', 'ALL', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$', 
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$'),

    -- order_idempotency_keys
    ('public', 'order_idempotency_keys', 'Users view own idempotency keys', 'SELECT', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*' || v_eq_cust_uid || '\s+or\s+' || v_admin || '[\s\(\)]*$', NULL),

    -- customer_addresses
    ('public', 'customer_addresses', 'Users manage their own addresses', 'ALL', 'public', 'PERMISSIVE',
     '^[\s\(\)]*' || v_eq_owner_uid || '\s+or\s+' || v_admin || '[\s\(\)]*$',
     '^[\s\(\)]*' || v_eq_owner_uid || '\s+or\s+' || v_admin || '[\s\(\)]*$'),

    -- banners
    ('public', 'banners', 'Public view active banners', 'SELECT', 'public', 'PERMISSIVE',
     '^[\s\(\)]*\(?\s*is_active(?:\s*=\s*true)?\s*\)?\s+or\s+\(?\s*' || v_admin || '[\s\(\)]*$', NULL),
    ('public', 'banners', 'Admins manage banners', 'ALL', 'public', 'PERMISSIVE',
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$',
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$'),
    ('public', 'banners', 'Admins insert banners', 'INSERT', 'public', 'PERMISSIVE',
     NULL, '^[\s\(\)]*' || v_admin || '[\s\(\)]*$'),
    ('public', 'banners', 'Admins update banners', 'UPDATE', 'public', 'PERMISSIVE',
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$',
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$'),
    ('public', 'banners', 'Admins delete banners', 'DELETE', 'public', 'PERMISSIVE',
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$', NULL),

    -- seller_payouts
    ('public', 'seller_payouts', 'Sellers and Admins view seller payouts', 'SELECT', 'public', 'PERMISSIVE',
     '^[\s\(\)]*' || v_uid_nn || '\s+and\s+' || v_payout_owner || '[\s\(\)]*\s+or\s+\(?\s*' || v_admin || '[\s\(\)]*$', NULL),
    ('public', 'seller_payouts', 'Admins manage seller payouts', 'ALL', 'public', 'PERMISSIVE',
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$',
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$'),
    ('public', 'seller_payouts', 'Admins insert seller payouts', 'INSERT', 'public', 'PERMISSIVE',
     NULL, '^[\s\(\)]*' || v_admin || '[\s\(\)]*$'),
    ('public', 'seller_payouts', 'Admins update seller payouts', 'UPDATE', 'public', 'PERMISSIVE',
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$',
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$'),
    ('public', 'seller_payouts', 'Admins delete seller payouts', 'DELETE', 'public', 'PERMISSIVE',
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$', NULL),

    -- admin_audit_logs
    ('public', 'admin_audit_logs', 'Only admins view audit logs', 'SELECT', 'public', 'PERMISSIVE',
     '^[\s\(\)]*' || v_admin || '[\s\(\)]*$', NULL),

    -- storage.objects (product-images bucket)
    ('storage', 'objects', 'Public can view product images', 'SELECT', 'public', 'PERMISSIVE', 
     '^[\s\(\)]*\(?bucket_id\s*=\s*''product-images''(::text)?\)?[\s\(\)]*$', NULL),
    ('storage', 'objects', 'Approved sellers upload product images', 'INSERT', 'authenticated', 'PERMISSIVE', 
     NULL, '^[\s\(\)]*\(?\s*\(?\s*bucket_id\s*=\s*''product-images''(?:::text)?\s*\)?\s*and\s*\(?\s*\(?\s*storage\.foldername\(\s*name\s*\)\s*\)?\s*\[1\]\s*=\s*\(?\s*' || v_uid || '\s*\)?::text\s*\)?\s*\)?\s*and\s*\(?\s*EXISTS\s*\(\s*SELECT\s+1\s+FROM\s+(?:public\.)?seller_shops(?:\s+[a-z_][a-z0-9_]*)?\s+WHERE\s+\(?\s*(?:' || v_eq_owner_uid || '\s+and\s+\(?\s*(?:[a-z_][a-z0-9_]*\.)?approval_status\s*=\s*''approved''(?:::text)?\s*\)?|\(?\s*(?:[a-z_][a-z0-9_]*\.)?approval_status\s*=\s*''approved''(?:::text)?\s*\)?\s+and\s+' || v_eq_owner_uid || ')\s*\)?\s*\)\s*\)?[\s\(\)]*$'),
    ('storage', 'objects', 'Approved sellers update own product images', 'UPDATE', 'authenticated', 'PERMISSIVE', 
     '^[\s\(\)]*\(?\s*\(?\s*bucket_id\s*=\s*''product-images''(?:::text)?\s*\)?\s*and\s*\(?\s*\(?\s*storage\.foldername\(\s*name\s*\)\s*\)?\s*\[1\]\s*=\s*\(?\s*' || v_uid || '\s*\)?::text\s*\)?\s*\)?\s*and\s*\(?\s*EXISTS\s*\(\s*SELECT\s+1\s+FROM\s+(?:public\.)?seller_shops(?:\s+[a-z_][a-z0-9_]*)?\s+WHERE\s+\(?\s*(?:' || v_eq_owner_uid || '\s+and\s+\(?\s*(?:[a-z_][a-z0-9_]*\.)?approval_status\s*=\s*''approved''(?:::text)?\s*\)?|\(?\s*(?:[a-z_][a-z0-9_]*\.)?approval_status\s*=\s*''approved''(?:::text)?\s*\)?\s+and\s+' || v_eq_owner_uid || ')\s*\)?\s*\)\s*\)?[\s\(\)]*$', 
     '^[\s\(\)]*\(?\s*\(?\s*bucket_id\s*=\s*''product-images''(?:::text)?\s*\)?\s*and\s*\(?\s*\(?\s*storage\.foldername\(\s*name\s*\)\s*\)?\s*\[1\]\s*=\s*\(?\s*' || v_uid || '\s*\)?::text\s*\)?\s*\)?\s*and\s*\(?\s*EXISTS\s*\(\s*SELECT\s+1\s+FROM\s+(?:public\.)?seller_shops(?:\s+[a-z_][a-z0-9_]*)?\s+WHERE\s+\(?\s*(?:' || v_eq_owner_uid || '\s+and\s+\(?\s*(?:[a-z_][a-z0-9_]*\.)?approval_status\s*=\s*''approved''(?:::text)?\s*\)?|\(?\s*(?:[a-z_][a-z0-9_]*\.)?approval_status\s*=\s*''approved''(?:::text)?\s*\)?\s+and\s+' || v_eq_owner_uid || ')\s*\)?\s*\)\s*\)?[\s\(\)]*$'),
    ('storage', 'objects', 'Approved sellers delete own product images', 'DELETE', 'authenticated', 'PERMISSIVE', 
     '^[\s\(\)]*\(?\s*\(?\s*bucket_id\s*=\s*''product-images''(?:::text)?\s*\)?\s*and\s*\(?\s*\(?\s*storage\.foldername\(\s*name\s*\)\s*\)?\s*\[1\]\s*=\s*\(?\s*' || v_uid || '\s*\)?::text\s*\)?\s*\)?\s*and\s*\(?\s*EXISTS\s*\(\s*SELECT\s+1\s+FROM\s+(?:public\.)?seller_shops(?:\s+[a-z_][a-z0-9_]*)?\s+WHERE\s+\(?\s*(?:' || v_eq_owner_uid || '\s+and\s+\(?\s*(?:[a-z_][a-z0-9_]*\.)?approval_status\s*=\s*''approved''(?:::text)?\s*\)?|\(?\s*(?:[a-z_][a-z0-9_]*\.)?approval_status\s*=\s*''approved''(?:::text)?\s*\)?\s+and\s+' || v_eq_owner_uid || ')\s*\)?\s*\)\s*\)?[\s\(\)]*$', NULL),
    ('storage', 'objects', 'Admins manage all product images', 'ALL', 'authenticated', 'PERMISSIVE', 
     '^[\s\(\)]*\(?\s*bucket_id\s*=\s*''product-images''(?:::text)?\s*\)?\s*and\s*' || v_admin || '[\s\(\)]*$', 
     '^[\s\(\)]*\(?\s*bucket_id\s*=\s*''product-images''(?:::text)?\s*\)?\s*and\s*' || v_admin || '[\s\(\)]*$'),

    -- storage.objects (seller-kyc-documents bucket)
    ('storage', 'objects', 'Sellers upload own KYC documents', 'INSERT', 'authenticated', 'PERMISSIVE', 
     NULL, '^[\s\(\)]*\(?\(?bucket_id\s*=\s*''seller-kyc-documents''(::text)?\)?\s*and\s*\(?\(?\(?storage\.foldername\(name\)\)?\[1\]\s*=\s*\(?(auth\.)?uid\(\)\)?::text\)?\)?[\s\(\)]*$'),
    ('storage', 'objects', 'Sellers view own KYC documents', 'SELECT', 'authenticated', 'PERMISSIVE', 
     '^[\s\(\)]*\(?\(?bucket_id\s*=\s*''seller-kyc-documents''(::text)?\)?\s*and\s*\(?\(?\(?storage\.foldername\(name\)\)?\[1\]\s*=\s*\(?(auth\.)?uid\(\)\)?::text\)?\)?[\s\(\)]*$', NULL),
    ('storage', 'objects', 'Sellers update own KYC documents', 'UPDATE', 'authenticated', 'PERMISSIVE', 
     '^[\s\(\)]*\(?\(?bucket_id\s*=\s*''seller-kyc-documents''(::text)?\)?\s*and\s*\(?\(?\(?storage\.foldername\(name\)\)?\[1\]\s*=\s*\(?(auth\.)?uid\(\)\)?::text\)?\)?\s*and\s*\(?\s*not\s*\(?\s*exists\s*\(\s*select\s+1\s+from\s+(public\.)?seller_shops(\s+[a-z_][a-z0-9_]*)?\s+where\s+\(?(\(?([a-z_][a-z0-9_]*\.)?owner_id\s*=\s*\(?(auth\.)?uid\(\)\)?\)?\s*and\s*\(?([a-z_][a-z0-9_]*\.)?approval_status\s*=\s*''approved''(::text)?\)?|\(?([a-z_][a-z0-9_]*\.)?approval_status\s*=\s*''approved''(::text)?\)?\s*and\s*\(?([a-z_][a-z0-9_]*\.)?owner_id\s*=\s*\(?(auth\.)?uid\(\)\)?\)?)\)?\s*\)\s*\)?\)?[\s\(\)]*$', 
     '^[\s\(\)]*\(?\(?bucket_id\s*=\s*''seller-kyc-documents''(::text)?\)?\s*and\s*\(?\(?\(?storage\.foldername\(name\)\)?\[1\]\s*=\s*\(?(auth\.)?uid\(\)\)?::text\)?\)?\s*and\s*\(?\s*not\s*\(?\s*exists\s*\(\s*select\s+1\s+from\s+(public\.)?seller_shops(\s+[a-z_][a-z0-9_]*)?\s+where\s+\(?(\(?([a-z_][a-z0-9_]*\.)?owner_id\s*=\s*\(?(auth\.)?uid\(\)\)?\)?\s*and\s*\(?([a-z_][a-z0-9_]*\.)?approval_status\s*=\s*''approved''(::text)?\)?|\(?([a-z_][a-z0-9_]*\.)?approval_status\s*=\s*''approved''(::text)?\)?\s*and\s*\(?([a-z_][a-z0-9_]*\.)?owner_id\s*=\s*\(?(auth\.)?uid\(\)\)?\)?)\)?\s*\)\s*\)?\)?[\s\(\)]*$'),
    ('storage', 'objects', 'Sellers delete own KYC documents', 'DELETE', 'authenticated', 'PERMISSIVE', 
     '^[\s\(\)]*\(?\(?bucket_id\s*=\s*''seller-kyc-documents''(::text)?\)?\s*and\s*\(?\(?\(?storage\.foldername\(name\)\)?\[1\]\s*=\s*\(?(auth\.)?uid\(\)\)?::text\)?\)?\s*and\s*\(?\s*not\s*\(?\s*exists\s*\(\s*select\s+1\s+from\s+(public\.)?seller_shops(\s+[a-z_][a-z0-9_]*)?\s+where\s+\(?(\(?([a-z_][a-z0-9_]*\.)?owner_id\s*=\s*\(?(auth\.)?uid\(\)\)?\)?\s*and\s*\(?([a-z_][a-z0-9_]*\.)?approval_status\s*=\s*''approved''(::text)?\)?|\(?([a-z_][a-z0-9_]*\.)?approval_status\s*=\s*''approved''(::text)?\)?\s*and\s*\(?([a-z_][a-z0-9_]*\.)?owner_id\s*=\s*\(?(auth\.)?uid\(\)\)?\)?)\)?\s*\)\s*\)?\)?[\s\(\)]*$', NULL),
    ('storage', 'objects', 'Admins manage all KYC documents', 'ALL', 'authenticated', 'PERMISSIVE', 
     '^[\s\(\)]*\(?\s*bucket_id\s*=\s*''seller-kyc-documents''(?:::text)?\s*\)?\s*and\s*' || v_admin || '[\s\(\)]*$', 
     '^[\s\(\)]*\(?\s*bucket_id\s*=\s*''seller-kyc-documents''(?:::text)?\s*\)?\s*and\s*' || v_admin || '[\s\(\)]*$');

  -- Scan existing policies on SARVEX tables and compare against approved catalog
  FOR pol IN (
    SELECT schemaname, tablename, policyname, permissive, cmd, roles, qual, with_check
    FROM pg_policies 
    WHERE (
      schemaname = 'public' 
      AND tablename IN (
        'customer_profiles', 
        'seller_shops', 
        'products', 
        'cart_items', 
        'orders', 
        'order_items', 
        'order_idempotency_keys',
        'reviews', 
        'wishlist_items', 
        'categories',
        'sarvex_admin_allowlist',
        'review_helpful_votes',
        'customer_addresses',
        'banners',
        'seller_payouts',
        'admin_audit_logs'
      )
    ) OR (
      schemaname = 'storage'
      AND tablename = 'objects'
    )
  ) LOOP
    -- 1. Preserve restrictive policies unconditionally
    IF pol.permissive = 'RESTRICTIVE' THEN
      RAISE NOTICE 'Preserving verified RESTRICTIVE policy "%" on %.%', pol.policyname, pol.schemaname, pol.tablename;
      CONTINUE;
    END IF;

    -- 2. Anti-bypass guard: Reject any permissive policy with dangerous disjunction bypasses
    -- (e.g., 'OR TRUE', 'TRUE OR', 'OR 1=1', 'OR NULL IS NULL') on protected tables
    IF (
      (pol.qual IS NOT NULL AND pol.qual ~* '(\bor\s+true\b|\btrue\s+or\b|\bor\s+1\s*=\s*1\b|\b1\s*=\s*1\s+or\b|\bor\s+null\s+is\s+null\b|\bor\s*''''\s*=\s*'''')')
      OR
      (pol.with_check IS NOT NULL AND pol.with_check ~* '(\bor\s+true\b|\btrue\s+or\b|\bor\s+1\s*=\s*1\b|\b1\s*=\s*1\s+or\b|\bor\s+null\s+is\s+null\b|\bor\s*''''\s*=\s*'''')')
    ) AND pol.policyname NOT IN ('Public can view all reviews', 'Users can view review votes', 'Public read categories') THEN
      RAISE EXCEPTION 'SARVEX SECURITY VIOLATION: Weaker disjunctive bypass detected in PERMISSIVE policy "%" on %.% (qual: %, with_check: %). Migration aborted to prevent RLS bypass.',
        pol.policyname, pol.schemaname, pol.tablename, pol.qual, pol.with_check
        USING ERRCODE = '42501';
    END IF;

    -- 3. Verify exact catalog specification for PERMISSIVE policy using strict anchored patterns, exact role matching, and qual/with_check parity
    SELECT EXISTS (
      SELECT 1 FROM sarvex_approved_policy_specs s
      WHERE s.schemaname = pol.schemaname
        AND s.tablename = pol.tablename
        AND s.policyname = pol.policyname
        AND s.cmd = pol.cmd
        AND s.permissive = pol.permissive
        AND pol.roles::text[] = ARRAY[s.target_role]
        AND (
          (s.qual_pattern IS NULL AND pol.qual IS NULL) OR
          (s.qual_pattern IS NOT NULL AND pol.qual IS NOT NULL AND pol.qual ~* s.qual_pattern)
        )
        AND (
          (s.with_check_pattern IS NULL AND pol.with_check IS NULL) OR
          (s.with_check_pattern IS NOT NULL AND pol.with_check IS NOT NULL AND pol.with_check ~* s.with_check_pattern)
        )
    ) INTO v_is_approved;

    IF v_is_approved THEN
      IF pol.schemaname = 'storage' AND pol.tablename = 'objects' AND NOT v_can_manage_storage THEN
        -- Hosted Supabase: storage.objects is owned by supabase_storage_admin; preserve verified approved storage policy without failing on DROP POLICY
        RAISE NOTICE 'Verified approved storage policy "%" on storage.objects; preserving in place (owned by %, current_user=%).',
          pol.policyname, COALESCE(v_storage_owner, 'unknown'), current_user;
      ELSE
        -- Exact approved managed SARVEX policy: drop cleanly so Section 15/16 can idempotently recreate latest definition
        EXECUTE format('DROP POLICY IF EXISTS %I ON %I.%I', pol.policyname, pol.schemaname, pol.tablename);
        RAISE NOTICE 'Verified and dropped approved managed policy "%" on %.% for refresh', pol.policyname, pol.schemaname, pol.tablename;
      END IF;
    ELSE
      -- Unknown, generic legacy (e.g. "Public Access", "Allow all"), or mismatched permissive policy: FAIL CLOSED
      RAISE EXCEPTION 'SARVEX SECURITY VIOLATION: Unrecognized or mismatched PERMISSIVE policy "%" (cmd: %, roles: %, qual: %, with_check: %) on table "%.%". Aborting migration to prevent RLS bypass. Remove or convert to RESTRICTIVE before running migration.', 
        pol.policyname, pol.cmd, pol.roles, pol.qual, pol.with_check, pol.schemaname, pol.tablename 
        USING ERRCODE = '42501';
    END IF;
  END LOOP;
END $$;

-- ============================================================================
-- 3. ENHANCE EXISTING: customer_profiles
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.customer_profiles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_id UUID UNIQUE NOT NULL,
  display_name TEXT,
  account_role TEXT DEFAULT 'customer',
  phone TEXT,
  email TEXT,
  city TEXT,
  state TEXT,
  pincode TEXT,
  address TEXT,
  avatar_url TEXT,
  created_at TIMESTAMPTZ DEFAULT NOW()
);

ALTER TABLE IF EXISTS public.customer_profiles 
  ALTER COLUMN id SET DEFAULT gen_random_uuid(),
  ALTER COLUMN account_role SET DEFAULT 'customer',
  ADD COLUMN IF NOT EXISTS phone TEXT,
  ADD COLUMN IF NOT EXISTS email TEXT,
  ADD COLUMN IF NOT EXISTS city TEXT,
  ADD COLUMN IF NOT EXISTS state TEXT,
  ADD COLUMN IF NOT EXISTS pincode TEXT,
  ADD COLUMN IF NOT EXISTS address TEXT,
  ADD COLUMN IF NOT EXISTS avatar_url TEXT;

-- Idempotent Catalog-Verified Hardening of UNIQUE (owner_id) on customer_profiles
DO $$
DECLARE
    v_attnum smallint;
    v_att_notnull boolean;
    v_existing_idx_name text;
    v_dup_count bigint;
BEGIN
    SELECT attnum, attnotnull INTO v_attnum, v_att_notnull
    FROM pg_attribute
    WHERE attrelid = 'public.customer_profiles'::regclass
      AND attname = 'owner_id' AND NOT attisdropped;

    IF v_attnum IS NULL THEN
        RAISE EXCEPTION 'Column owner_id missing on public.customer_profiles';
    END IF;

    IF NOT v_att_notnull THEN
        RAISE EXCEPTION 'Column owner_id on public.customer_profiles must be NOT NULL for unique constraint';
    END IF;

    -- Check for ANY existing valid, ready, non-partial, non-expression 1-key B-tree unique index
    SELECT c.relname INTO v_existing_idx_name
    FROM pg_index i
    JOIN pg_class c ON c.oid = i.indexrelid
    JOIN pg_am am ON am.oid = c.relam
    WHERE i.indrelid = 'public.customer_profiles'::regclass
      AND am.amname = 'btree'
      AND i.indisunique = true
      AND i.indisvalid = true
      AND i.indisready = true
      AND i.indpred IS NULL
      AND i.indexprs IS NULL
      AND i.indnatts = 1
      AND i.indnkeyatts = 1
      AND i.indkey[0] = v_attnum
    LIMIT 1;

    IF v_existing_idx_name IS NOT NULL THEN
        RAISE NOTICE 'Valid unique index % already covers customer_profiles(owner_id)', v_existing_idx_name;
        RETURN;
    END IF;

    -- Pre-check duplicate owner_ids before attempting constraint creation (ZERO DATA LOSS)
    SELECT count(*) INTO v_dup_count
    FROM (
        SELECT owner_id
        FROM public.customer_profiles
        GROUP BY owner_id
        HAVING count(*) > 1
    ) dups;

    IF v_dup_count > 0 THEN
        RAISE EXCEPTION 'Cannot add unique constraint: found % duplicate owner_id records in customer_profiles. Data preservation policy forbids automatic deletion. Manual remediation required.', v_dup_count;
    END IF;

    -- Collision check on target constraint and relation name
    IF EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.customer_profiles'::regclass
          AND conname = 'customer_profiles_owner_id_key'
    ) OR EXISTS (
        SELECT 1 FROM pg_class
        WHERE relname = 'customer_profiles_owner_id_key'
          AND relnamespace = 'public'::regnamespace
    ) THEN
        RAISE EXCEPTION 'Identifier customer_profiles_owner_id_key already exists with mismatched definition';
    END IF;

    ALTER TABLE public.customer_profiles
        ADD CONSTRAINT customer_profiles_owner_id_key
        UNIQUE (owner_id);

    RAISE NOTICE 'Added constraint customer_profiles_owner_id_key successfully';
END $$;

-- Secure Auth signup provisioning: every new Auth user receives a customer-only profile.
-- Supports email-confirmation flows without an active client session and never overwrites existing admin/seller roles.
CREATE OR REPLACE FUNCTION public.handle_new_sarvex_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
BEGIN
  INSERT INTO public.customer_profiles (owner_id, display_name, email, phone, account_role)
  VALUES (
    NEW.id,
    COALESCE(
      NULLIF(trim(NEW.raw_user_meta_data ->> 'display_name'), ''),
      NULLIF(trim(NEW.raw_user_meta_data ->> 'full_name'), ''),
      NULLIF(trim(NEW.raw_user_meta_data ->> 'name'), ''),
      NULLIF(split_part(COALESCE(NEW.email, ''), '@', 1), '')
    ),
    NEW.email,
    NULLIF(trim(NEW.raw_user_meta_data ->> 'phone'), ''),
    'customer'
  )
  ON CONFLICT (owner_id) DO NOTHING;

  RETURN NEW;
END;
$$;

ALTER FUNCTION public.handle_new_sarvex_user() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.handle_new_sarvex_user() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.handle_new_sarvex_user() TO service_role;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'supabase_auth_admin') THEN
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.handle_new_sarvex_user() TO supabase_auth_admin';
  END IF;
END $$;

DROP TRIGGER IF EXISTS on_auth_user_created_sarvex ON auth.users;
CREATE TRIGGER on_auth_user_created_sarvex
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION public.handle_new_sarvex_user();

-- ============================================================================
-- 4. ENHANCE EXISTING: seller_shops
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.seller_shops (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_id UUID NOT NULL,
  shop_name TEXT NOT NULL,
  approval_status TEXT DEFAULT 'pending' CHECK (approval_status IN ('pending', 'approved', 'rejected', 'suspended')),
  owner_name TEXT,
  phone TEXT,
  email TEXT,
  city TEXT,
  state TEXT,
  pincode TEXT,
  pickup_address TEXT,
  upi_id TEXT,
  bank_account TEXT,
  ifsc_code TEXT,
  kyc_document_path TEXT,
  commission_rate NUMERIC DEFAULT 10.0 CHECK (commission_rate >= 0 AND commission_rate <= 100),
  rating NUMERIC DEFAULT 0.0 CHECK (rating >= 0 AND rating <= 5),
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

ALTER TABLE IF EXISTS public.seller_shops 
  ALTER COLUMN id SET DEFAULT gen_random_uuid(),
  ALTER COLUMN approval_status SET DEFAULT 'pending',
  ADD COLUMN IF NOT EXISTS owner_name TEXT,
  ADD COLUMN IF NOT EXISTS phone TEXT,
  ADD COLUMN IF NOT EXISTS email TEXT,
  ADD COLUMN IF NOT EXISTS city TEXT,
  ADD COLUMN IF NOT EXISTS state TEXT,
  ADD COLUMN IF NOT EXISTS pincode TEXT,
  ADD COLUMN IF NOT EXISTS pickup_address TEXT,
  ADD COLUMN IF NOT EXISTS upi_id TEXT,
  ADD COLUMN IF NOT EXISTS bank_account TEXT,
  ADD COLUMN IF NOT EXISTS ifsc_code TEXT,
  ADD COLUMN IF NOT EXISTS kyc_document_path TEXT,
  ADD COLUMN IF NOT EXISTS commission_rate NUMERIC DEFAULT 10.0,
  ADD COLUMN IF NOT EXISTS rating NUMERIC DEFAULT 0.0 CHECK (rating >= 0 AND rating <= 5),
  ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ DEFAULT NOW();

ALTER TABLE IF EXISTS public.seller_shops 
  ALTER COLUMN commission_rate SET DEFAULT 10.0,
  ALTER COLUMN rating SET DEFAULT 0.0;

-- Idempotent Catalog-Verified Hardening of seller_shops_approval_status_check ('pending', 'approved', 'rejected', 'suspended')
DO $$
DECLARE
    v_attnum smallint;
    v_r record;
    v_extracted_vals text[];
    v_target_vals text[] := ARRAY['approved', 'pending', 'rejected', 'suspended'];
    v_legacy_vals text[] := ARRAY['approved', 'pending', 'rejected'];
    v_has_logical_operators boolean;
    v_exact_match_count int := 0;
    v_unrecognized_count int := 0;
    v_unrecognized_details text := '';
BEGIN
    SELECT attnum INTO v_attnum
    FROM pg_attribute
    WHERE attrelid = 'public.seller_shops'::regclass
      AND attname = 'approval_status'
      AND NOT attisdropped;

    IF v_attnum IS NULL THEN
        RAISE EXCEPTION 'Column approval_status missing on public.seller_shops';
    END IF;

    FOR v_r IN
        SELECT c.oid, c.conname, pg_get_constraintdef(c.oid) AS cdef
        FROM pg_constraint c
        WHERE c.conrelid = 'public.seller_shops'::regclass
          AND c.contype = 'c'
          AND c.conkey = ARRAY[v_attnum]
    LOOP
        v_has_logical_operators := (
            v_r.cdef ~* '\m(AND|OR|NOT|IS\s+NULL|IS\s+NOT\s+NULL|CASE|WHEN|THEN|ELSE|LIKE|ILIKE|BETWEEN)\M'
            OR v_r.cdef ~ '(!=|<>|[><])'
        );

        IF v_has_logical_operators THEN
            v_unrecognized_count := v_unrecognized_count + 1;
            v_unrecognized_details := v_unrecognized_details || format('%I: contains operators in "%s"; ', v_r.conname, v_r.cdef);
            CONTINUE;
        END IF;

        SELECT array_agg(DISTINCT val ORDER BY val) INTO v_extracted_vals
        FROM (
            SELECT (regexp_matches(v_r.cdef, '''([^'']+)''', 'g'))[1] AS val
        ) s;

        IF v_extracted_vals = v_target_vals THEN
            v_exact_match_count := v_exact_match_count + 1;
        ELSIF v_extracted_vals = v_legacy_vals THEN
            EXECUTE format('ALTER TABLE public.seller_shops DROP CONSTRAINT %I', v_r.conname);
            RAISE NOTICE 'Dropped legacy 3-value seller_shops approval_status constraint: %', v_r.conname;
        ELSE
            v_unrecognized_count := v_unrecognized_count + 1;
            v_unrecognized_details := v_unrecognized_details || format('%I: unexpected values %s; ', v_r.conname, v_extracted_vals::text);
        END IF;
    END LOOP;

    IF v_unrecognized_count > 0 THEN
        RAISE EXCEPTION 'Aborting migration: Found % unrecognized check constraint(s) on seller_shops.approval_status: %',
            v_unrecognized_count, v_unrecognized_details;
    END IF;

    IF v_exact_match_count = 0 THEN
        IF EXISTS (
            SELECT 1 FROM pg_constraint
            WHERE conrelid = 'public.seller_shops'::regclass
              AND conname = 'seller_shops_approval_status_check'
        ) THEN
            RAISE EXCEPTION 'Constraint name collision: seller_shops_approval_status_check already exists with mismatched definition.';
        END IF;

        ALTER TABLE public.seller_shops
            ADD CONSTRAINT seller_shops_approval_status_check
            CHECK (approval_status IN ('pending', 'approved', 'rejected', 'suspended'));
        RAISE NOTICE 'Added seller_shops_approval_status_check (4 values) successfully';
    ELSIF v_exact_match_count = 1 THEN
        RAISE NOTICE 'Exact 4-value seller_shops.approval_status constraint already present. Retained.';
    ELSE
        RAISE EXCEPTION 'Detected % duplicate exact constraints on seller_shops.approval_status.', v_exact_match_count;
    END IF;
END $$;

-- Idempotent Catalog-Verified Hardening of seller_shops_commission_rate_check (commission_rate >= 0 AND commission_rate <= 100)
DO $$
DECLARE
    v_cdef text;
    v_invalid_count bigint;
BEGIN
    SELECT pg_get_constraintdef(c.oid) INTO v_cdef
    FROM pg_constraint c
    WHERE c.conrelid = 'public.seller_shops'::regclass
      AND c.conname = 'seller_shops_commission_rate_check'
      AND c.contype = 'c';

    IF v_cdef IS NOT NULL THEN
        RAISE NOTICE 'Constraint seller_shops_commission_rate_check already exists on public.seller_shops';
        RETURN;
    END IF;

    SELECT count(*) INTO v_invalid_count
    FROM public.seller_shops
    WHERE commission_rate IS NOT NULL AND (commission_rate < 0 OR commission_rate > 100);

    IF v_invalid_count > 0 THEN
        RAISE EXCEPTION 'Cannot add constraint seller_shops_commission_rate_check: found % shop(s) with commission_rate outside [0, 100]. Manual remediation required.', v_invalid_count
            USING ERRCODE = '23514';
    END IF;

    ALTER TABLE public.seller_shops
        ADD CONSTRAINT seller_shops_commission_rate_check
        CHECK (commission_rate >= 0 AND commission_rate <= 100);

    RAISE NOTICE 'Added constraint seller_shops_commission_rate_check successfully';
END $$;

-- ============================================================================
-- 5. ENHANCE EXISTING: products
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.products (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_shop_id UUID REFERENCES public.seller_shops(id) ON DELETE CASCADE,
  product_name TEXT NOT NULL,
  description TEXT,
  price_inr NUMERIC NOT NULL CHECK (price_inr >= 0),
  mrp NUMERIC,
  category TEXT NOT NULL,
  stock_quantity INTEGER DEFAULT 0 CHECK (stock_quantity >= 0),
  discount_percent NUMERIC DEFAULT 0 CHECK (discount_percent >= 0 AND discount_percent <= 100),
  image_url TEXT,
  rating NUMERIC DEFAULT 0.0 CHECK (rating >= 0 AND rating <= 5),
  rating_count INTEGER DEFAULT 0 CHECK (rating_count >= 0),
  is_featured BOOLEAN DEFAULT FALSE,
  badge TEXT DEFAULT NULL,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW(),
  CONSTRAINT products_mrp_check CHECK (mrp IS NULL OR mrp >= price_inr)
);

ALTER TABLE IF EXISTS public.products 
  ALTER COLUMN id SET DEFAULT gen_random_uuid(),
  ADD COLUMN IF NOT EXISTS mrp NUMERIC,
  ADD COLUMN IF NOT EXISTS discount_percent NUMERIC DEFAULT 0,
  ADD COLUMN IF NOT EXISTS is_featured BOOLEAN DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS badge TEXT DEFAULT NULL,
  ADD COLUMN IF NOT EXISTS rating_count INTEGER DEFAULT 0 CHECK (rating_count >= 0);

ALTER TABLE IF EXISTS public.products 
  ALTER COLUMN rating SET DEFAULT 0.0,
  ALTER COLUMN rating_count SET DEFAULT 0,
  ALTER COLUMN badge SET DEFAULT NULL;

-- Idempotent Catalog-Verified Hardening of products_mrp_check (mrp IS NULL OR mrp >= price_inr)
DO $$
DECLARE
    v_cdef text;
    v_norm_cdef text;
    v_invalid_count bigint;
    v_con_rec record;
BEGIN
    -- 1. Check if constraint products_mrp_check exists on public.products and verify catalog definition
    SELECT pg_get_constraintdef(c.oid) INTO v_cdef
    FROM pg_constraint c
    WHERE c.conrelid = 'public.products'::regclass
      AND c.conname = 'products_mrp_check'
      AND c.contype = 'c';

    IF v_cdef IS NOT NULL THEN
        -- Normalize definition: remove outer/inner parentheses and collapse whitespace
        v_norm_cdef := trim(regexp_replace(regexp_replace(lower(v_cdef), '[()]', '', 'g'), '\s+', ' ', 'g'));

        -- Verify expression equivalence to: CHECK (mrp IS NULL OR mrp >= price_inr)
        IF v_norm_cdef IN (
            'check mrp is null or mrp >= price_inr',
            'check mrp >= price_inr or mrp is null',
            'check mrp is null or price_inr <= mrp',
            'check price_inr <= mrp or mrp is null',
            'check mrp is null or mrp >= price_inr::numeric',
            'check mrp >= price_inr::numeric or mrp is null',
            'check mrp is null or price_inr::numeric <= mrp',
            'check price_inr::numeric <= mrp or mrp is null'
        ) THEN
            RAISE NOTICE 'Constraint products_mrp_check already exists on public.products with verified catalog definition: %', v_cdef;
            RETURN;
        ELSE
            -- Incompatible definition: fail closed without dropping or modifying the existing constraint
            RAISE EXCEPTION 'Constraint products_mrp_check exists on public.products with incompatible definition "%" (normalized: "%"). Expected "CHECK (mrp IS NULL OR mrp >= price_inr)". Aborting migration to prevent data integrity violation.',
                v_cdef, v_norm_cdef
                USING ERRCODE = '42804';
        END IF;
    END IF;

    -- 2. Check if an equivalent check constraint exists under a different name
    FOR v_con_rec IN (
        SELECT c.conname, pg_get_constraintdef(c.oid) AS cdef
        FROM pg_constraint c
        WHERE c.conrelid = 'public.products'::regclass
          AND c.contype = 'c'
    ) LOOP
        v_norm_cdef := trim(regexp_replace(regexp_replace(lower(v_con_rec.cdef), '[()]', '', 'g'), '\s+', ' ', 'g'));
        IF v_norm_cdef IN (
            'check mrp is null or mrp >= price_inr',
            'check mrp >= price_inr or mrp is null',
            'check mrp is null or price_inr <= mrp',
            'check price_inr <= mrp or mrp is null',
            'check mrp is null or mrp >= price_inr::numeric',
            'check mrp >= price_inr::numeric or mrp is null',
            'check mrp is null or price_inr::numeric <= mrp',
            'check price_inr::numeric <= mrp or mrp is null'
        ) THEN
            RAISE NOTICE 'An equivalent constraint % already exists on public.products with verified catalog definition: %', v_con_rec.conname, v_con_rec.cdef;
            RETURN;
        END IF;
    END LOOP;

    -- 3. Pre-check existing records for constraint violation (ZERO DATA LOSS & EXPLICIT DIAGNOSTIC)
    SELECT count(*) INTO v_invalid_count
    FROM public.products
    WHERE mrp IS NOT NULL AND mrp < price_inr;

    IF v_invalid_count > 0 THEN
        RAISE EXCEPTION 'Cannot add constraint products_mrp_check: found % product record(s) where mrp < price_inr. Data preservation policy forbids automatic modification. Manual remediation required.', v_invalid_count
            USING ERRCODE = '23514';
    END IF;

    -- 4. Add constraint safely
    ALTER TABLE public.products
        ADD CONSTRAINT products_mrp_check
        CHECK (mrp IS NULL OR mrp >= price_inr);

    RAISE NOTICE 'Added constraint products_mrp_check successfully';
END $$;

-- Idempotent Catalog-Verified Hardening of products_discount_percent_check (discount_percent >= 0 AND discount_percent <= 100)
DO $$
DECLARE
    v_cdef text;
    v_invalid_count bigint;
BEGIN
    SELECT pg_get_constraintdef(c.oid) INTO v_cdef
    FROM pg_constraint c
    WHERE c.conrelid = 'public.products'::regclass
      AND c.conname = 'products_discount_percent_check'
      AND c.contype = 'c';

    IF v_cdef IS NOT NULL THEN
        RAISE NOTICE 'Constraint products_discount_percent_check already exists on public.products';
        RETURN;
    END IF;

    SELECT count(*) INTO v_invalid_count
    FROM public.products
    WHERE discount_percent IS NOT NULL AND (discount_percent < 0 OR discount_percent > 100);

    IF v_invalid_count > 0 THEN
        RAISE EXCEPTION 'Cannot add constraint products_discount_percent_check: found % product(s) with discount_percent outside [0, 100]. Manual remediation required.', v_invalid_count
            USING ERRCODE = '23514';
    END IF;

    ALTER TABLE public.products
        ADD CONSTRAINT products_discount_percent_check
        CHECK (discount_percent >= 0 AND discount_percent <= 100);

    RAISE NOTICE 'Added constraint products_discount_percent_check successfully';
END $$;

-- ============================================================================
-- 6. ENHANCE EXISTING: cart_items
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.cart_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_id UUID NOT NULL,
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE CASCADE,
  quantity INTEGER DEFAULT 1 CHECK (quantity > 0),
  created_at TIMESTAMPTZ DEFAULT NOW()
);

ALTER TABLE IF EXISTS public.cart_items 
  ALTER COLUMN id SET DEFAULT gen_random_uuid();

-- Idempotent Catalog-Verified Hardening of UNIQUE (owner_id, product_id) on cart_items
DO $$
DECLARE
    v_att_owner smallint;
    v_att_product smallint;
    v_owner_notnull boolean;
    v_product_notnull boolean;
    v_existing_idx_name text;
    v_dup_count bigint;
BEGIN
    SELECT attnum, attnotnull INTO v_att_owner, v_owner_notnull
    FROM pg_attribute
    WHERE attrelid = 'public.cart_items'::regclass
      AND attname = 'owner_id' AND NOT attisdropped;

    SELECT attnum, attnotnull INTO v_att_product, v_product_notnull
    FROM pg_attribute
    WHERE attrelid = 'public.cart_items'::regclass
      AND attname = 'product_id' AND NOT attisdropped;

    IF v_att_owner IS NULL OR v_att_product IS NULL THEN
        RAISE EXCEPTION 'Required columns owner_id or product_id missing on public.cart_items';
    END IF;

    IF NOT (v_owner_notnull AND v_product_notnull) THEN
        RAISE EXCEPTION 'Columns owner_id and product_id on public.cart_items must both be NOT NULL for unique constraint';
    END IF;

    -- Check for ANY existing valid, ready, non-partial, non-expression 2-key B-tree unique index
    SELECT c.relname INTO v_existing_idx_name
    FROM pg_index i
    JOIN pg_class c ON c.oid = i.indexrelid
    JOIN pg_am am ON am.oid = c.relam
    WHERE i.indrelid = 'public.cart_items'::regclass
      AND am.amname = 'btree'
      AND i.indisunique = true
      AND i.indisvalid = true
      AND i.indisready = true
      AND i.indpred IS NULL
      AND i.indexprs IS NULL
      AND i.indnatts = 2
      AND i.indnkeyatts = 2
      AND (
          (i.indkey[0] = v_att_owner AND i.indkey[1] = v_att_product) OR
          (i.indkey[0] = v_att_product AND i.indkey[1] = v_att_owner)
      )
    LIMIT 1;

    IF v_existing_idx_name IS NOT NULL THEN
        RAISE NOTICE 'Valid unique index % already covers cart_items(owner_id, product_id)', v_existing_idx_name;
        RETURN;
    END IF;

    -- Pre-check duplicate rows before attempting constraint creation (ZERO DATA LOSS)
    SELECT count(*) INTO v_dup_count
    FROM (
        SELECT owner_id, product_id
        FROM public.cart_items
        GROUP BY owner_id, product_id
        HAVING count(*) > 1
    ) dups;

    IF v_dup_count > 0 THEN
        RAISE EXCEPTION 'Cannot add unique constraint: found % duplicate (owner_id, product_id) records in cart_items. Data preservation policy forbids automatic deletion. Manual remediation required.', v_dup_count;
    END IF;

    -- Collision check on target constraint and relation name
    IF EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.cart_items'::regclass
          AND conname = 'cart_items_owner_product_key'
    ) OR EXISTS (
        SELECT 1 FROM pg_class
        WHERE relname = 'cart_items_owner_product_key'
          AND relnamespace = 'public'::regnamespace
    ) THEN
        RAISE EXCEPTION 'Identifier cart_items_owner_product_key already exists with mismatched definition';
    END IF;

    ALTER TABLE public.cart_items
        ADD CONSTRAINT cart_items_owner_product_key
        UNIQUE (owner_id, product_id);

    RAISE NOTICE 'Added constraint cart_items_owner_product_key successfully';
END $$;

-- ============================================================================
-- 7. CREATE NEW MARKETPLACE TABLES
-- ============================================================================

-- Orders Table
CREATE TABLE IF NOT EXISTS public.orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  order_code TEXT UNIQUE NOT NULL,
  customer_id UUID,
  customer_name TEXT NOT NULL,
  customer_phone TEXT NOT NULL,
  customer_email TEXT,
  shipping_address TEXT NOT NULL,
  city TEXT NOT NULL,
  state TEXT NOT NULL,
  pincode TEXT NOT NULL,
  total_amount NUMERIC NOT NULL CHECK (total_amount >= 0),
  payment_method TEXT DEFAULT 'cod' CHECK (payment_method IN ('cod', 'upi', 'card')),
  status TEXT DEFAULT 'placed' CHECK (status IN ('placed', 'confirmed', 'packed', 'shipped', 'out_for_delivery', 'delivered', 'cancelled')),
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- Order Idempotency Keys Table (Checkout duplicate & replay protection)
CREATE TABLE IF NOT EXISTS public.order_idempotency_keys (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  idempotency_key TEXT NOT NULL,
  customer_id UUID NOT NULL,
  order_id UUID NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  request_hash TEXT NOT NULL DEFAULT '',
  response_payload JSONB NOT NULL,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  CONSTRAINT order_idempotency_keys_cust_key_key UNIQUE (customer_id, idempotency_key)
);

ALTER TABLE IF EXISTS public.order_idempotency_keys
  ADD COLUMN IF NOT EXISTS request_hash TEXT DEFAULT '';

-- Idempotent schema evolution & safe backfill for public.orders on existing databases
ALTER TABLE IF EXISTS public.orders 
  ALTER COLUMN id SET DEFAULT gen_random_uuid(),
  ADD COLUMN IF NOT EXISTS customer_email TEXT,
  ADD COLUMN IF NOT EXISTS payment_method TEXT DEFAULT 'cod',
  ADD COLUMN IF NOT EXISTS status TEXT DEFAULT 'placed',
  ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ DEFAULT NOW();

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_attribute 
    WHERE attrelid = 'public.orders'::regclass 
      AND attname = 'order_code' 
      AND NOT attisdropped
  ) THEN
    ALTER TABLE public.orders ADD COLUMN order_code TEXT;
    UPDATE public.orders
    SET order_code = 'SRX-' || TO_CHAR(COALESCE(created_at, NOW()), 'YYMMDD') || '-' || UPPER(SUBSTRING(REPLACE(id::text, '-', '') FROM 1 FOR 10))
    WHERE order_code IS NULL;
    ALTER TABLE public.orders ALTER COLUMN order_code SET NOT NULL;
    ALTER TABLE public.orders ADD CONSTRAINT orders_order_code_key UNIQUE (order_code);
    RAISE NOTICE 'Added and backfilled order_code on existing public.orders table';
  END IF;
END $$;

-- Order Items Table
CREATE TABLE IF NOT EXISTS public.order_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id UUID NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  product_id UUID REFERENCES public.products(id) ON DELETE SET NULL,
  seller_shop_id UUID REFERENCES public.seller_shops(id) ON DELETE SET NULL,
  product_name TEXT NOT NULL,
  price_inr NUMERIC NOT NULL CHECK (price_inr >= 0),
  quantity INTEGER NOT NULL CHECK (quantity > 0),
  commission_rate NUMERIC DEFAULT 10.0 CHECK (commission_rate >= 0 AND commission_rate <= 100),
  commission_amount NUMERIC DEFAULT 0.0 CHECK (commission_amount >= 0),
  seller_payable_amount NUMERIC DEFAULT 0.0 CHECK (seller_payable_amount >= 0),
  image_url TEXT,
  item_status TEXT DEFAULT 'placed' CHECK (item_status IN ('placed', 'confirmed', 'packed', 'shipped', 'out_for_delivery', 'delivered', 'cancelled')),
  created_at TIMESTAMPTZ DEFAULT NOW()
);

-- Idempotent schema evolution for public.order_items on existing databases
ALTER TABLE IF EXISTS public.order_items
  ALTER COLUMN id SET DEFAULT gen_random_uuid(),
  ADD COLUMN IF NOT EXISTS seller_shop_id UUID REFERENCES public.seller_shops(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS commission_rate NUMERIC DEFAULT 10.0,
  ADD COLUMN IF NOT EXISTS commission_amount NUMERIC DEFAULT 0.0,
  ADD COLUMN IF NOT EXISTS seller_payable_amount NUMERIC DEFAULT 0.0,
  ADD COLUMN IF NOT EXISTS image_url TEXT,
  ADD COLUMN IF NOT EXISTS item_status TEXT DEFAULT 'placed',
  ADD COLUMN IF NOT EXISTS created_at TIMESTAMPTZ DEFAULT NOW();

-- Idempotent Hardened CHECK Constraint Validation for order_items.item_status
DO $$
DECLARE
    v_attnum smallint;
    v_r record;
    v_extracted_vals text[];
    v_target_vals text[] := ARRAY['cancelled', 'confirmed', 'delivered', 'out_for_delivery', 'packed', 'placed', 'shipped'];
    v_legacy_5_vals text[] := ARRAY['cancelled', 'confirmed', 'delivered', 'placed', 'shipped'];
    v_legacy_4_vals text[] := ARRAY['cancelled', 'confirmed', 'placed', 'shipped'];
    v_legacy_6_vals text[] := ARRAY['cancelled', 'confirmed', 'delivered', 'out_for_delivery', 'placed', 'shipped'];
    v_has_logical_operators boolean;
    v_exact_match_count int := 0;
    v_unrecognized_count int := 0;
    v_unrecognized_details text := '';
BEGIN
    SELECT attnum INTO v_attnum
    FROM pg_attribute
    WHERE attrelid = 'public.order_items'::regclass
      AND attname = 'item_status'
      AND NOT attisdropped;

    IF v_attnum IS NULL THEN
        -- Column does not exist on existing legacy table; add it cleanly
        ALTER TABLE public.order_items
            ADD COLUMN item_status TEXT DEFAULT 'placed'
            CHECK (item_status IN ('placed', 'confirmed', 'packed', 'shipped', 'out_for_delivery', 'delivered', 'cancelled'));
        RAISE NOTICE 'Added item_status column with 7-value check constraint to order_items';
        RETURN;
    END IF;

    -- Inspect all single-column CHECK constraints belonging exclusively to item_status
    FOR v_r IN
        SELECT c.oid, c.conname, pg_get_constraintdef(c.oid) AS cdef
        FROM pg_constraint c
        WHERE c.conrelid = 'public.order_items'::regclass
          AND c.contype = 'c'
          AND c.conkey = ARRAY[v_attnum]
    LOOP
        -- Fail-closed: Detect any logical connectives, NULL-bypasses or relational operators
        v_has_logical_operators := (
            v_r.cdef ~* '\m(AND|OR|NOT|IS\s+NULL|IS\s+NOT\s+NULL|CASE|WHEN|THEN|ELSE|LIKE|ILIKE|BETWEEN)\M'
            OR v_r.cdef ~ '(!=|<>|[><])'
        );

        IF v_has_logical_operators THEN
            v_unrecognized_count := v_unrecognized_count + 1;
            v_unrecognized_details := v_unrecognized_details || format('%I: contains operators in "%s"; ', v_r.conname, v_r.cdef);
            CONTINUE;
        END IF;

        -- Extract all distinct quoted string literals
        SELECT array_agg(DISTINCT val ORDER BY val) INTO v_extracted_vals
        FROM (
            SELECT (regexp_matches(v_r.cdef, '''([^'']+)''', 'g'))[1] AS val
        ) s;

        -- Exact set matching without operator pollution
        IF v_extracted_vals = v_target_vals THEN
            v_exact_match_count := v_exact_match_count + 1;
        ELSIF v_extracted_vals = v_legacy_5_vals OR v_extracted_vals = v_legacy_4_vals OR v_extracted_vals = v_legacy_6_vals THEN
            EXECUTE format('ALTER TABLE public.order_items DROP CONSTRAINT %I', v_r.conname);
            RAISE NOTICE 'Dropped legacy status constraint: %', v_r.conname;
        ELSE
            v_unrecognized_count := v_unrecognized_count + 1;
            v_unrecognized_details := v_unrecognized_details || format('%I: unexpected values %s; ', v_r.conname, v_extracted_vals::text);
        END IF;
    END LOOP;

    -- Fail-closed on any unrecognized or ambiguous business rule
    IF v_unrecognized_count > 0 THEN
        RAISE EXCEPTION 'Aborting migration: Found % unrecognized check constraint(s) on order_items.item_status: %',
            v_unrecognized_count, v_unrecognized_details;
    END IF;

    IF v_exact_match_count = 0 THEN
        IF EXISTS (
            SELECT 1 FROM pg_constraint
            WHERE conrelid = 'public.order_items'::regclass
              AND conname = 'order_items_item_status_check'
        ) THEN
            RAISE EXCEPTION 'Constraint name collision: order_items_item_status_check already exists with mismatched definition.';
        END IF;

        ALTER TABLE public.order_items
            ADD CONSTRAINT order_items_item_status_check
            CHECK (item_status IN ('placed', 'confirmed', 'packed', 'shipped', 'out_for_delivery', 'delivered', 'cancelled'));
        RAISE NOTICE 'Added order_items_item_status_check successfully';
    ELSIF v_exact_match_count = 1 THEN
        RAISE NOTICE 'Exact 7-value constraint already present and verified pure. Retained.';
    ELSE
        RAISE EXCEPTION 'Detected % duplicate exact constraints on order_items.item_status. Manual review required.', v_exact_match_count;
    END IF;
END $$;

-- Reviews Table
CREATE TABLE IF NOT EXISTS public.reviews (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL,
  customer_name TEXT NOT NULL,
  customer_city TEXT,
  rating INTEGER NOT NULL CHECK (rating >= 1 AND rating <= 5),
  title TEXT NOT NULL,
  comment TEXT NOT NULL,
  is_verified_buyer BOOLEAN DEFAULT FALSE,
  helpful_count INTEGER DEFAULT 0 CHECK (helpful_count >= 0),
  created_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE (product_id, customer_id)
);

-- Idempotent schema evolution for public.reviews on existing databases
ALTER TABLE IF EXISTS public.reviews
  ALTER COLUMN id SET DEFAULT gen_random_uuid(),
  ADD COLUMN IF NOT EXISTS is_verified_buyer BOOLEAN DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS helpful_count INTEGER DEFAULT 0;

-- Review Helpful Votes Table (Strict duplicate vote prevention)
CREATE TABLE IF NOT EXISTS public.review_helpful_votes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  review_id UUID NOT NULL REFERENCES public.reviews(id) ON DELETE CASCADE,
  user_id UUID NOT NULL,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE (review_id, user_id)
);

-- Idempotent Catalog-Verified Hardening of review_helpful_votes(review_id, user_id)
DO $$
DECLARE
    v_att_review smallint;
    v_att_user smallint;
    v_review_notnull boolean;
    v_user_notnull boolean;
    v_existing_idx_name text;
    v_dup_count bigint;
BEGIN
    -- Verify attribute presence and NOT NULL status
    SELECT attnum, attnotnull INTO v_att_review, v_review_notnull
    FROM pg_attribute
    WHERE attrelid = 'public.review_helpful_votes'::regclass
      AND attname = 'review_id' AND NOT attisdropped;

    SELECT attnum, attnotnull INTO v_att_user, v_user_notnull
    FROM pg_attribute
    WHERE attrelid = 'public.review_helpful_votes'::regclass
      AND attname = 'user_id' AND NOT attisdropped;

    IF v_att_review IS NULL OR v_att_user IS NULL THEN
        RAISE EXCEPTION 'Required columns review_id or user_id missing on public.review_helpful_votes';
    END IF;

    IF NOT (v_review_notnull AND v_user_notnull) THEN
        RAISE EXCEPTION 'Aborting unique constraint: review_id and user_id must both be NOT NULL for strict uniqueness';
    END IF;

    -- Check for ANY existing valid, ready, non-partial, non-expression 2-key B-tree unique index
    SELECT c.relname INTO v_existing_idx_name
    FROM pg_index i
    JOIN pg_class c ON c.oid = i.indexrelid
    JOIN pg_am am ON am.oid = c.relam
    WHERE i.indrelid = 'public.review_helpful_votes'::regclass
      AND am.amname = 'btree'
      AND i.indisunique = true
      AND i.indisvalid = true
      AND i.indisready = true
      AND i.indpred IS NULL
      AND i.indexprs IS NULL
      AND i.indnatts = 2
      AND i.indnkeyatts = 2
      AND (
          (i.indkey[0] = v_att_review AND i.indkey[1] = v_att_user) OR
          (i.indkey[0] = v_att_user AND i.indkey[1] = v_att_review)
      )
    LIMIT 1;

    IF v_existing_idx_name IS NOT NULL THEN
        RAISE NOTICE 'Valid unique index % already covers review_helpful_votes(review_id, user_id)', v_existing_idx_name;
        RETURN;
    END IF;

    -- Pre-check for duplicate rows before attempting constraint creation (ZERO DATA LOSS)
    SELECT count(*) INTO v_dup_count
    FROM (
        SELECT review_id, user_id
        FROM public.review_helpful_votes
        GROUP BY review_id, user_id
        HAVING count(*) > 1
    ) dups;

    IF v_dup_count > 0 THEN
        RAISE EXCEPTION 'Cannot add unique constraint: found % duplicate (review_id, user_id) pairs in public.review_helpful_votes. Data preservation policy forbids automatic deletion. Manual remediation required.', v_dup_count;
    END IF;

    -- Collision check on target constraint and relation name
    IF EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.review_helpful_votes'::regclass
          AND conname = 'review_helpful_votes_review_id_user_id_key'
    ) OR EXISTS (
        SELECT 1 FROM pg_class
        WHERE relname = 'review_helpful_votes_review_id_user_id_key'
          AND relnamespace = 'public'::regnamespace
    ) THEN
        RAISE EXCEPTION 'Identifier review_helpful_votes_review_id_user_id_key already exists with mismatched definition';
    END IF;

    -- Apply unique constraint
    ALTER TABLE public.review_helpful_votes
        ADD CONSTRAINT review_helpful_votes_review_id_user_id_key
        UNIQUE (review_id, user_id);

    RAISE NOTICE 'Added constraint review_helpful_votes_review_id_user_id_key successfully';
END $$;

-- Wishlist Table
CREATE TABLE IF NOT EXISTS public.wishlist_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_id UUID NOT NULL,
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE CASCADE,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(owner_id, product_id)
);

-- Idempotent Catalog-Verified Hardening of UNIQUE (owner_id, product_id) on wishlist_items
DO $$
DECLARE
    v_att_owner smallint;
    v_att_product smallint;
    v_owner_notnull boolean;
    v_product_notnull boolean;
    v_existing_idx_name text;
    v_dup_count bigint;
BEGIN
    SELECT attnum, attnotnull INTO v_att_owner, v_owner_notnull
    FROM pg_attribute
    WHERE attrelid = 'public.wishlist_items'::regclass
      AND attname = 'owner_id' AND NOT attisdropped;

    SELECT attnum, attnotnull INTO v_att_product, v_product_notnull
    FROM pg_attribute
    WHERE attrelid = 'public.wishlist_items'::regclass
      AND attname = 'product_id' AND NOT attisdropped;

    IF v_att_owner IS NULL OR v_att_product IS NULL THEN
        RAISE EXCEPTION 'Required columns owner_id or product_id missing on public.wishlist_items';
    END IF;

    IF NOT (v_owner_notnull AND v_product_notnull) THEN
        RAISE EXCEPTION 'Columns owner_id and product_id on public.wishlist_items must both be NOT NULL for unique constraint';
    END IF;

    -- Check for ANY existing valid, ready, non-partial, non-expression 2-key B-tree unique index
    SELECT c.relname INTO v_existing_idx_name
    FROM pg_index i
    JOIN pg_class c ON c.oid = i.indexrelid
    JOIN pg_am am ON am.oid = c.relam
    WHERE i.indrelid = 'public.wishlist_items'::regclass
      AND am.amname = 'btree'
      AND i.indisunique = true
      AND i.indisvalid = true
      AND i.indisready = true
      AND i.indpred IS NULL
      AND i.indexprs IS NULL
      AND i.indnatts = 2
      AND i.indnkeyatts = 2
      AND (
          (i.indkey[0] = v_att_owner AND i.indkey[1] = v_att_product) OR
          (i.indkey[0] = v_att_product AND i.indkey[1] = v_att_owner)
      )
    LIMIT 1;

    IF v_existing_idx_name IS NOT NULL THEN
        RAISE NOTICE 'Valid unique index % already covers wishlist_items(owner_id, product_id)', v_existing_idx_name;
        RETURN;
    END IF;

    -- Pre-check duplicate rows before attempting constraint creation (ZERO DATA LOSS)
    SELECT count(*) INTO v_dup_count
    FROM (
        SELECT owner_id, product_id
        FROM public.wishlist_items
        GROUP BY owner_id, product_id
        HAVING count(*) > 1
    ) dups;

    IF v_dup_count > 0 THEN
        RAISE EXCEPTION 'Cannot add unique constraint: found % duplicate (owner_id, product_id) records in wishlist_items. Data preservation policy forbids automatic deletion. Manual remediation required.', v_dup_count;
    END IF;

    -- Collision check on target constraint and relation name
    IF EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.wishlist_items'::regclass
          AND conname = 'wishlist_items_owner_product_key'
    ) OR EXISTS (
        SELECT 1 FROM pg_class
        WHERE relname = 'wishlist_items_owner_product_key'
          AND relnamespace = 'public'::regnamespace
    ) THEN
        RAISE EXCEPTION 'Identifier wishlist_items_owner_product_key already exists with mismatched definition';
    END IF;

    ALTER TABLE public.wishlist_items
        ADD CONSTRAINT wishlist_items_owner_product_key
        UNIQUE (owner_id, product_id);

    RAISE NOTICE 'Added constraint wishlist_items_owner_product_key successfully';
END $$;

-- Categories Table
CREATE TABLE IF NOT EXISTS public.categories (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  slug TEXT UNIQUE NOT NULL,
  icon TEXT,
  image_url TEXT,
  item_count INTEGER DEFAULT 0
);

-- Admin Allowlist Table
CREATE TABLE IF NOT EXISTS public.sarvex_admin_allowlist (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID UNIQUE,
  email TEXT UNIQUE,
  created_at TIMESTAMPTZ DEFAULT NOW()
);

-- Idempotent Hardening of UNIQUE (user_id) on sarvex_admin_allowlist
DO $$
DECLARE
    v_attnum smallint;
    v_existing_conname text;
    v_dup_uids bigint;
BEGIN
    SELECT attnum INTO v_attnum
    FROM pg_attribute
    WHERE attrelid = 'public.sarvex_admin_allowlist'::regclass
      AND attname = 'user_id'
      AND NOT attisdropped;

    IF v_attnum IS NULL THEN
        RAISE EXCEPTION 'Column user_id missing on public.sarvex_admin_allowlist';
    END IF;

    -- 1. Check for ANY existing UNIQUE constraint covering exactly (user_id)
    SELECT conname INTO v_existing_conname
    FROM pg_constraint
    WHERE conrelid = 'public.sarvex_admin_allowlist'::regclass
      AND contype = 'u'
      AND conkey = ARRAY[v_attnum];

    IF v_existing_conname IS NOT NULL THEN
        RAISE NOTICE 'Unique constraint % already covers sarvex_admin_allowlist(user_id)', v_existing_conname;
        RETURN;
    END IF;

    -- 2. Pre-check duplicate non-null user_ids (STRICT ZERO DATA LOSS)
    SELECT count(*) INTO v_dup_uids
    FROM (
        SELECT user_id
        FROM public.sarvex_admin_allowlist
        WHERE user_id IS NOT NULL
        GROUP BY user_id
        HAVING count(*) > 1
    ) d;

    IF v_dup_uids > 0 THEN
        RAISE EXCEPTION 'Cannot add unique constraint: found % duplicate non-null user_id assignments in sarvex_admin_allowlist. Manual remediation required.', v_dup_uids;
    END IF;

    -- 3. Verify target name collision on constraint or class
    IF EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.sarvex_admin_allowlist'::regclass
          AND conname = 'sarvex_admin_allowlist_user_id_key'
    ) OR EXISTS (
        SELECT 1 FROM pg_class
        WHERE relname = 'sarvex_admin_allowlist_user_id_key'
          AND relnamespace = 'public'::regnamespace
    ) THEN
        RAISE EXCEPTION 'Identifier sarvex_admin_allowlist_user_id_key already exists with mismatched definition';
    END IF;

    -- 4. Add constraint safely
    ALTER TABLE public.sarvex_admin_allowlist
        ADD CONSTRAINT sarvex_admin_allowlist_user_id_key
        UNIQUE (user_id);

    RAISE NOTICE 'Added constraint sarvex_admin_allowlist_user_id_key successfully';
END $$;

-- Idempotent Catalog-Verified Hardening of UNIQUE (lower(trim(email))) on sarvex_admin_allowlist
DO $$
DECLARE
    v_relid oid;
    v_attnum smallint;
    v_email_collation oid;
    v_existing_idx_name text;
    v_dup_email_groups bigint;
BEGIN
    v_relid := pg_catalog.to_regclass('public.sarvex_admin_allowlist');
    IF v_relid IS NULL THEN
        RAISE EXCEPTION 'Table public.sarvex_admin_allowlist does not exist';
    END IF;

    SELECT attnum, attcollation INTO v_attnum, v_email_collation
    FROM pg_catalog.pg_attribute
    WHERE attrelid = v_relid
      AND attname = 'email'
      AND NOT attisdropped;

    IF v_attnum IS NULL THEN
        RAISE EXCEPTION 'Column email missing on public.sarvex_admin_allowlist';
    END IF;

    -- 1. Check for ANY existing valid, ready, unique, non-partial B-tree index covering (lower(trim(email)))
    -- with matching email collation and built-in default pg_catalog.text_ops operator class
    SELECT c.relname INTO v_existing_idx_name
    FROM pg_catalog.pg_index i
    JOIN pg_catalog.pg_class c ON c.oid = i.indexrelid
    JOIN pg_catalog.pg_am am ON am.oid = c.relam
    JOIN pg_catalog.pg_opclass opc ON opc.oid = i.indclass[0]
    WHERE i.indrelid = v_relid
      AND am.amname = 'btree'
      AND i.indisunique = true
      AND i.indisvalid = true
      AND i.indisready = true
      AND i.indpred IS NULL
      AND i.indexprs IS NOT NULL
      AND i.indnatts = 1
      AND i.indnkeyatts = 1
      AND i.indkey[0] = 0
      AND v_email_collation <> 0
      AND i.indcollation[0] = v_email_collation
      AND opc.opcmethod = am.oid
      AND opc.opcnamespace = 'pg_catalog'::regnamespace
      AND opc.opcname = 'text_ops'
      AND opc.opcintype = 'pg_catalog.text'::regtype
      AND opc.opcdefault = true
      AND regexp_replace(
            lower(pg_catalog.pg_get_expr(i.indexprs, i.indrelid)),
            '\y(pg_catalog|public)\.',
            '',
            'g'
          ) ~ '^\(*lower\(\s*b?trim\(\s*email\s*\)\s*\)\)*$'
    LIMIT 1;

    IF v_existing_idx_name IS NOT NULL THEN
        RAISE NOTICE 'Valid unique normalized email index % already covers sarvex_admin_allowlist(lower(trim(email)))', v_existing_idx_name;
        RETURN;
    END IF;

    -- 2. Pre-check duplicate non-NULL normalized emails (STRICT ZERO DATA LOSS; no silent mutation/deletion)
    SELECT count(*) INTO v_dup_email_groups
    FROM (
        SELECT lower(trim(email)) AS norm_email
        FROM public.sarvex_admin_allowlist
        WHERE email IS NOT NULL
        GROUP BY lower(trim(email))
        HAVING count(*) > 1
    ) dup_emails;

    IF v_dup_email_groups > 0 THEN
        RAISE EXCEPTION 'Cannot create normalized unique email index on public.sarvex_admin_allowlist: found % duplicate normalized email group(s) via lower(trim(email)). Manual review and remediation required; no existing admin records were modified or deleted.', v_dup_email_groups;
    END IF;

    -- 3. Guard against object-name collisions in public schema or table constraints
    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_class c
        WHERE c.relname = 'sarvex_admin_allowlist_email_norm_idx'
          AND c.relnamespace = 'public'::regnamespace
    ) OR EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint con
        WHERE con.conrelid = v_relid
          AND con.conname = 'sarvex_admin_allowlist_email_norm_idx'
    ) THEN
        RAISE EXCEPTION 'Identifier sarvex_admin_allowlist_email_norm_idx already exists with a mismatched or invalid definition';
    END IF;

    -- 4. Create unique normalized email expression index transactionally (no CONCURRENTLY inside BEGIN/COMMIT)
    CREATE UNIQUE INDEX sarvex_admin_allowlist_email_norm_idx
        ON public.sarvex_admin_allowlist ((lower(trim(email))));

    RAISE NOTICE 'Created unique normalized email index sarvex_admin_allowlist_email_norm_idx successfully';
END $$;

-- Customer Delivery Addresses Table (Multiple saved addresses per user)
CREATE TABLE IF NOT EXISTS public.customer_addresses (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_id UUID NOT NULL,
  label TEXT NOT NULL DEFAULT 'Home',
  full_name TEXT NOT NULL,
  phone TEXT NOT NULL,
  address_line TEXT NOT NULL,
  city TEXT NOT NULL,
  state TEXT NOT NULL,
  pincode TEXT NOT NULL,
  is_default BOOLEAN NOT NULL DEFAULT FALSE,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- Marketplace Promotional Banners Table (Admin managed)
CREATE TABLE IF NOT EXISTS public.banners (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tag TEXT NOT NULL,
  title TEXT NOT NULL,
  subtitle TEXT NOT NULL,
  feature_text TEXT,
  cta_text TEXT NOT NULL DEFAULT 'Explore',
  cta_action TEXT NOT NULL DEFAULT 'explore' CHECK (cta_action IN ('explore', 'register_seller', 'category')),
  cta_category TEXT,
  theme TEXT NOT NULL DEFAULT 'blue' CHECK (theme IN ('blue', 'orange', 'dark', 'emerald')),
  sort_order INTEGER NOT NULL DEFAULT 0,
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- Seller Payouts Ledger Table
CREATE TABLE IF NOT EXISTS public.seller_payouts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_shop_id UUID NOT NULL REFERENCES public.seller_shops(id) ON DELETE CASCADE,
  gross_amount NUMERIC NOT NULL CHECK (gross_amount >= 0),
  commission_amount NUMERIC NOT NULL CHECK (commission_amount >= 0),
  net_payable NUMERIC NOT NULL CHECK (net_payable >= 0),
  payout_status TEXT NOT NULL DEFAULT 'pending' CHECK (payout_status IN ('pending', 'processing', 'settled', 'failed')),
  reference_note TEXT,
  settled_at TIMESTAMPTZ,
  created_by UUID,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- Immutable Admin Audit Logs Table
CREATE TABLE IF NOT EXISTS public.admin_audit_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  actor_id UUID,
  actor_role TEXT,
  action TEXT NOT NULL,
  target_table TEXT NOT NULL,
  target_id TEXT,
  details JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ DEFAULT NOW()
);

-- ============================================================================
-- 8. PERFORMANCE INDEXES
-- ============================================================================
CREATE INDEX IF NOT EXISTS idx_products_category ON public.products(category);
CREATE INDEX IF NOT EXISTS idx_products_seller_shop ON public.products(seller_shop_id);
CREATE INDEX IF NOT EXISTS idx_cart_items_owner ON public.cart_items(owner_id);
CREATE INDEX IF NOT EXISTS idx_orders_customer ON public.orders(customer_id);
CREATE INDEX IF NOT EXISTS idx_order_items_order ON public.order_items(order_id);
CREATE INDEX IF NOT EXISTS idx_order_items_seller_shop ON public.order_items(seller_shop_id);
CREATE INDEX IF NOT EXISTS idx_reviews_product ON public.reviews(product_id);
CREATE INDEX IF NOT EXISTS idx_reviews_customer ON public.reviews(customer_id);
CREATE INDEX IF NOT EXISTS idx_review_votes_rev_user ON public.review_helpful_votes(review_id, user_id);
CREATE INDEX IF NOT EXISTS idx_wishlist_owner ON public.wishlist_items(owner_id);
CREATE INDEX IF NOT EXISTS idx_customer_addresses_owner ON public.customer_addresses(owner_id);
CREATE INDEX IF NOT EXISTS idx_banners_active_order ON public.banners(is_active, sort_order);
CREATE INDEX IF NOT EXISTS idx_seller_payouts_shop ON public.seller_payouts(seller_shop_id);
CREATE INDEX IF NOT EXISTS idx_admin_audit_logs_created ON public.admin_audit_logs(created_at DESC);

-- ============================================================================
-- 9. SECURED VIEWS WITH IN-PLACE REPLACEMENT & ZERO-CASCADE DEPENDENCY SAFETY
-- Preserves existing view OIDs, grants, and object dependencies in-place.
-- Strips financial and sensitive columns safely. Drops with CASCADE are strictly prohibited.
-- ============================================================================
DO $$
DECLARE
  v_view_oid oid;
  v_dep_count int;
  v_dep_names text;
  v_existing_cols text[];
  v_views_to_check RECORD;
BEGIN
  -- Forward stub for is_sarvex_admin to allow view/helper definition prior to section 10
  CREATE OR REPLACE FUNCTION public.is_sarvex_admin()
  RETURNS BOOLEAN
  LANGUAGE sql
  SET search_path = pg_catalog, public, pg_temp
  AS 'SELECT false;';

  -- Inspect each managed view to ensure compatible in-place replacement and dependency safety
  FOR v_views_to_check IN (
    SELECT 'profiles' AS viewname, 
           ARRAY['id', 'user_id', 'full_name', 'email', 'phone', 'role', 'avatar_url', 'created_at']::text[] AS expected_cols
    UNION ALL
    SELECT 'sellers' AS viewname, 
           ARRAY['id', 'user_id', 'store_name', 'owner_name', 'city', 'state', 'pincode', 'status', 'rating', 'created_at']::text[] AS expected_cols
    UNION ALL
    SELECT 'seller_order_items_view' AS viewname, 
           ARRAY['id', 'order_id', 'product_id', 'seller_id', 'quantity', 'unit_price', 'item_subtotal', 'item_status', 'order_date', 'delivery_address', 'delivery_city', 'delivery_state', 'delivery_pincode', 'delivery_phone', 'delivery_name']::text[] AS expected_cols
  ) LOOP
    SELECT c.oid INTO v_view_oid
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = v_views_to_check.viewname AND c.relkind = 'v';

    IF v_view_oid IS NOT NULL THEN
      -- Fetch current column names of the existing view ordered by attnum
      SELECT array_agg(a.attname ORDER BY a.attnum) INTO v_existing_cols
      FROM pg_attribute a
      WHERE a.attrelid = v_view_oid AND a.attnum > 0 AND NOT a.attisdropped;

      -- Check external objects depending on this view
      SELECT count(*), string_agg(coalesce(c.relname, p.proname, d.objid::text), ', ')
      INTO v_dep_count, v_dep_names
      FROM pg_depend d
      LEFT JOIN pg_rewrite rw ON rw.oid = d.objid
      LEFT JOIN pg_class c ON c.oid = rw.ev_class
      LEFT JOIN pg_proc p ON p.oid = d.objid
      WHERE d.refobjid = v_view_oid
        AND d.refclassid = 'pg_class'::regclass
        AND d.deptype = 'n'
        AND (rw.ev_class IS NULL OR rw.ev_class <> v_view_oid);

      -- If column signatures differ, PostgreSQL CREATE OR REPLACE VIEW cannot replace in-place (42P16)
      IF v_existing_cols IS DISTINCT FROM v_views_to_check.expected_cols THEN
        IF v_dep_count > 0 THEN
          RAISE EXCEPTION 'Cannot replace view public.%: existing view has incompatible columns (current: %, expected: %) and % dependent object(s) [%] depend on it. Manual migration required to avoid breaking dependencies. DROP CASCADE is strictly prohibited.', 
            v_views_to_check.viewname, v_existing_cols, v_views_to_check.expected_cols, v_dep_count, v_dep_names
            USING ERRCODE = '2BP01';
        ELSE
          -- 0 dependencies: safe to drop cleanly without CASCADE and recreate
          EXECUTE format('DROP VIEW public.%I', v_views_to_check.viewname);
          RAISE NOTICE 'Dropped existing view public.% with incompatible columns cleanly (0 dependencies existed)', v_views_to_check.viewname;
        END IF;
      ELSE
        -- Columns match perfectly: in-place replacement will succeed, preserving view OID, dependencies, and grants
        RAISE NOTICE 'View public.% column structure is compatible. Preserving view OID, dependencies, and grants via in-place replacement.', v_views_to_check.viewname;
      END IF;
    END IF;
  END LOOP;
END $$;

-- Narrowly scoped SECURITY DEFINER helpers backing security_invoker = true views:
-- 1) Public approved seller discovery projection (never exposes banking, KYC, phone, email, or unapproved shops)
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
  WHERE s.approval_status = 'approved';
$$;

ALTER FUNCTION public.get_approved_seller_profiles() OWNER TO postgres;

-- 2) Narrow order delivery header helper for verified sellers or admins (never exposes total_amount, customer_email, or payment_method)
CREATE OR REPLACE FUNCTION public.get_seller_order_delivery_header(p_order_id UUID)
RETURNS TABLE (
  order_id UUID,
  order_date TIMESTAMPTZ,
  delivery_address TEXT,
  delivery_city TEXT,
  delivery_state TEXT,
  delivery_pincode TEXT,
  delivery_phone TEXT,
  delivery_name TEXT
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
    o.customer_name AS delivery_name
  FROM public.orders o
  WHERE o.id = p_order_id;
END;
$$;

ALTER FUNCTION public.get_seller_order_delivery_header(UUID) OWNER TO postgres;

CREATE OR REPLACE VIEW public.profiles 
WITH (security_invoker = true) AS 
  SELECT id, owner_id AS user_id, display_name AS full_name, email, phone, account_role AS role, avatar_url, created_at 
  FROM public.customer_profiles;

ALTER VIEW public.profiles OWNER TO postgres;

CREATE OR REPLACE VIEW public.sellers 
WITH (security_barrier = true, security_invoker = true) AS 
  SELECT 
    id, 
    user_id, 
    store_name, 
    owner_name, 
    city, 
    state, 
    pincode, 
    status, 
    rating, 
    created_at 
  FROM public.get_approved_seller_profiles();

ALTER VIEW public.sellers OWNER TO postgres;

CREATE OR REPLACE VIEW public.seller_order_items_view 
WITH (security_barrier = true, security_invoker = true) AS
  SELECT 
    oi.id,
    oi.order_id,
    oi.product_id,
    oi.seller_shop_id AS seller_id,
    oi.quantity,
    oi.price_inr AS unit_price,
    (oi.price_inr * oi.quantity) AS item_subtotal,
    oi.item_status,
    hdr.order_date,
    hdr.delivery_address,
    hdr.delivery_city,
    hdr.delivery_state,
    hdr.delivery_pincode,
    hdr.delivery_phone,
    hdr.delivery_name
  FROM public.order_items oi
  JOIN public.seller_shops s ON s.id = oi.seller_shop_id
  CROSS JOIN LATERAL public.get_seller_order_delivery_header(oi.order_id) hdr
  WHERE (
    (s.owner_id = auth.uid() AND s.approval_status = 'approved')
    OR public.is_sarvex_admin()
  );

ALTER VIEW public.seller_order_items_view OWNER TO postgres;

-- ============================================================================
-- 10. SECURITY DEFINER FUNCTIONS (WITH EXPLICIT search_path & ROLE RESTRICTIONS)
-- ============================================================================

-- A. is_sarvex_admin(): Hardened admin verification requiring verified email & trusted identity
CREATE OR REPLACE FUNCTION public.is_sarvex_admin()
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
DECLARE
  v_uid UUID;
  v_pg_role TEXT;
  v_jwt_role TEXT;
  v_jwt_claims_raw TEXT;
  v_email TEXT;
  v_confirmed TIMESTAMPTZ;
  v_is_admin BOOLEAN := FALSE;
BEGIN
  -- Resolve active PostgreSQL execution role (enforced by engine, cannot be forged via JWT GUCs)
  v_pg_role := COALESCE(NULLIF(current_setting('role', true), 'none'), session_user::text);

  -- Resolve optional PostgREST JWT role claim without trusting it for privileged roles
  BEGIN
    v_jwt_role := NULLIF(current_setting('request.jwt.claim.role', true), '');
  EXCEPTION WHEN OTHERS THEN
    v_jwt_role := NULL;
  END;

  IF v_jwt_role IS NULL THEN
    BEGIN
      v_jwt_claims_raw := NULLIF(current_setting('request.jwt.claims', true), '');
      IF v_jwt_claims_raw IS NOT NULL THEN
        v_jwt_role := NULLIF((v_jwt_claims_raw::jsonb ->> 'role'), '');
      END IF;
    EXCEPTION WHEN OTHERS THEN
      v_jwt_role := NULL;
    END;
  END IF;

  -- 1. Direct administrative session via psql / CLI (outside HTTP PostgREST context)
  IF session_user IN ('postgres', 'supabase_admin')
     AND v_pg_role IN ('postgres', 'supabase_admin')
     AND v_jwt_role IS NULL THEN
    RETURN TRUE;
  END IF;

  -- 2. Supabase internal service_role backend operations (requires verified active DB role)
  IF v_pg_role = 'service_role'
     AND (v_jwt_role IS NULL OR v_jwt_role = 'service_role') THEN
    RETURN TRUE;
  END IF;

  -- 3. Authenticated client caller check (fails closed for anon, spoofed claims, and stale subjects)
  IF v_pg_role <> 'authenticated'
     OR COALESCE(v_jwt_role, '') <> 'authenticated' THEN
    RETURN FALSE;
  END IF;

  v_uid := auth.uid();
  IF v_uid IS NULL THEN
    RETURN FALSE;
  END IF;

  -- 4. Verified email from trusted auth.users table
  SELECT email, email_confirmed_at
  INTO v_email, v_confirmed
  FROM auth.users
  WHERE id = v_uid
    AND deleted_at IS NULL;

  IF v_email IS NULL OR v_confirmed IS NULL THEN
    RETURN FALSE;
  END IF;

  -- 5. Strict Allowlist match: Bound UID + matching normalized email
  -- Database-side instant revocation: removing user_id or row instantly revokes admin status
  SELECT EXISTS (
    SELECT 1
    FROM public.sarvex_admin_allowlist a
    WHERE a.user_id = v_uid
      AND lower(trim(a.email)) = lower(trim(v_email))
  ) INTO v_is_admin;

  RETURN COALESCE(v_is_admin, FALSE);
END;
$$;

ALTER FUNCTION public.is_sarvex_admin() OWNER TO postgres;

-- B. claim_sarvex_admin_seat(): Atomic first-claim of allowlist seat with 64-bit advisory locking
DO $$
DECLARE
    v_func_oid oid;
    v_ret_typename text;
    v_dep_count int;
BEGIN
    SELECT p.oid, t.typname
    INTO v_func_oid, v_ret_typename
    FROM pg_proc p
    JOIN pg_type t ON t.oid = p.prorettype
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' 
      AND p.proname = 'claim_sarvex_admin_seat'
      AND p.pronargs = 0;

    -- Only drop if an existing conflicting return type requires it for 42P13 avoidance
    IF v_func_oid IS NOT NULL AND v_ret_typename <> 'jsonb' THEN
        -- Inspect dependent objects where claim_sarvex_admin_seat is the referenced object
        SELECT count(*) INTO v_dep_count
        FROM pg_depend d
        WHERE d.refobjid = v_func_oid
          AND d.refclassid = 'pg_proc'::regclass
          AND d.deptype IN ('n', 'a');

        IF v_dep_count > 0 THEN
            RAISE EXCEPTION 'Cannot drop legacy claim_sarvex_admin_seat: % dependent database object(s) depend on this function. Manual migration required.', v_dep_count;
        END IF;

        DROP FUNCTION public.claim_sarvex_admin_seat();
        RAISE NOTICE 'Dropped legacy signature of claim_sarvex_admin_seat (returned %) to allow upgrade to jsonb', v_ret_typename;
    END IF;
END $$;

CREATE OR REPLACE FUNCTION public.claim_sarvex_admin_seat()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
DECLARE
    v_caller_uid uuid;
    v_caller_email text;
    v_norm_email text;
    v_email_confirmed timestamptz;
    v_existing_seat_id uuid;
    v_target_seat_id uuid;
    v_updated_rows int;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RETURN jsonb_build_object('success', false, 'error', 'Authentication required', 'code', '42501');
    END IF;

    -- Fetch trusted email and confirmed timestamp from auth.users
    SELECT email, email_confirmed_at
    INTO v_caller_email, v_email_confirmed
    FROM auth.users
    WHERE id = v_caller_uid;

    IF v_caller_email IS NULL THEN
        RETURN jsonb_build_object('success', false, 'error', 'User record missing in auth.users', 'code', '42501');
    END IF;

    IF v_email_confirmed IS NULL THEN
        RETURN jsonb_build_object('success', false, 'error', 'Email verification required before claiming administrator seat', 'code', '42501');
    END IF;

    v_norm_email := lower(trim(v_caller_email));

    -- Acquire 64-bit transaction-level advisory lock on normalized email hash to serialize claims
    PERFORM pg_advisory_xact_lock(hashtextextended('sarvex_admin_claim:' || v_norm_email, 0));

    -- Post-lock Check 1: Does caller already hold a bound seat?
    SELECT id INTO v_existing_seat_id
    FROM public.sarvex_admin_allowlist
    WHERE user_id = v_caller_uid
    LIMIT 1;

    IF v_existing_seat_id IS NOT NULL THEN
        RETURN jsonb_build_object(
            'success', true, 
            'already_claimed', true, 
            'seat_id', v_existing_seat_id,
            'message', 'Admin seat is already bound to your account.'
        );
    END IF;

    -- Post-lock Check 2: Find earliest unclaimed seat for this normalized email
    SELECT id INTO v_target_seat_id
    FROM public.sarvex_admin_allowlist
    WHERE lower(trim(email)) = v_norm_email
      AND user_id IS NULL
    ORDER BY created_at ASC, id ASC
    LIMIT 1
    FOR UPDATE;

    IF v_target_seat_id IS NULL THEN
        RETURN jsonb_build_object(
            'success', false, 
            'error', 'No unclaimed admin seat available for this verified email.',
            'code', '42501'
        );
    END IF;

    -- Atomic assignment (sarvex_admin_allowlist schema has: id UUID, user_id UUID, email TEXT, created_at TIMESTAMPTZ)
    UPDATE public.sarvex_admin_allowlist
    SET user_id = v_caller_uid
    WHERE id = v_target_seat_id
      AND user_id IS NULL;

    GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
    IF v_updated_rows != 1 THEN
        RETURN jsonb_build_object(
            'success', false, 
            'error', 'Concurrent modification detected during seat claim',
            'code', '40001'
        );
    END IF;

    -- Synchronize customer profile account_role with confirmed admin status (upsert safely)
    INSERT INTO public.customer_profiles (owner_id, email, display_name, account_role)
    VALUES (v_caller_uid, v_norm_email, split_part(v_norm_email, '@', 1), 'admin')
    ON CONFLICT (owner_id) DO UPDATE
      SET account_role = 'admin',
          email = COALESCE(public.customer_profiles.email, EXCLUDED.email);

    RETURN jsonb_build_object(
        'success', true, 
        'already_claimed', false, 
        'seat_id', v_target_seat_id,
        'email', v_norm_email,
        'message', 'Admin seat claimed successfully.'
    );
END;
$$;

ALTER FUNCTION public.claim_sarvex_admin_seat() OWNER TO postgres;

-- A3. bootstrap_first_admin(p_target_email): Atomic bootstrap of the very first platform administrator
DO $$
DECLARE
    v_func_oid oid;
    v_dep_count int;
BEGIN
    SELECT p.oid
    INTO v_func_oid
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname = 'bootstrap_first_admin'
      AND p.pronargs = 0;

    IF v_func_oid IS NOT NULL THEN
        SELECT count(*) INTO v_dep_count
        FROM pg_depend d
        WHERE d.refobjid = v_func_oid
          AND d.refclassid = 'pg_proc'::regclass
          AND d.deptype IN ('n', 'a');

        IF v_dep_count > 0 THEN
            RAISE EXCEPTION 'Cannot drop legacy bootstrap_first_admin(): % dependent database object(s) depend on this function. Manual migration required.', v_dep_count;
        END IF;

        DROP FUNCTION public.bootstrap_first_admin();
        RAISE NOTICE 'Dropped legacy zero-argument bootstrap_first_admin() before creating bootstrap_first_admin(TEXT)';
    END IF;
END $$;

CREATE OR REPLACE FUNCTION public.bootstrap_first_admin(p_target_email TEXT)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
DECLARE
  v_jwt_role TEXT;
  v_norm_email TEXT;
  v_target_uid UUID;
  v_email_confirmed TIMESTAMPTZ;
  v_display_name TEXT;
  v_existing_admin_count INTEGER;
BEGIN
  -- Security check: Restrict execution strictly to service_role or direct database admin session
  v_jwt_role := COALESCE(current_setting('request.jwt.claim.role', true), '');
  IF NOT (
    v_jwt_role = 'service_role'
    OR (session_user IN ('postgres', 'supabase_admin') AND v_jwt_role = '')
  ) THEN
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

  -- 1. Fetch single active trusted user record and confirmation status from auth.users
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

  -- 2. Concurrency Control: Acquire EXCLUSIVE table lock on sarvex_admin_allowlist
  -- This serializes any concurrent first-admin bootstrap attempts so only one can succeed
  LOCK TABLE public.sarvex_admin_allowlist IN EXCLUSIVE MODE;

  -- 3. Check if ANY administrator already exists in allowlist
  SELECT count(*) INTO v_existing_admin_count
  FROM public.sarvex_admin_allowlist;

  IF v_existing_admin_count > 0 THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'Platform administrator bootstrapping is permanently closed. Administrator(s) already exist.',
      'code', '42501'
    );
  END IF;

  -- 4. Insert verified target user into allowlist
  INSERT INTO public.sarvex_admin_allowlist (id, user_id, email, created_at)
  VALUES (gen_random_uuid(), v_target_uid, v_norm_email, NOW());

  -- 5. Upsert customer profile so profile exists immediately with account_role = 'admin'
  INSERT INTO public.customer_profiles (owner_id, email, display_name, account_role)
  VALUES (v_target_uid, v_norm_email, v_display_name, 'admin')
  ON CONFLICT (owner_id) DO UPDATE
    SET account_role = 'admin',
        email = COALESCE(public.customer_profiles.email, EXCLUDED.email),
        display_name = COALESCE(NULLIF(trim(public.customer_profiles.display_name), ''), EXCLUDED.display_name);

  RETURN jsonb_build_object(
    'success', true,
    'message', 'Initial platform administrator seat claimed successfully.',
    'email', v_norm_email
  );
END;
$$;

ALTER FUNCTION public.bootstrap_first_admin(TEXT) OWNER TO postgres;

-- A4. bootstrap_first_admin_for_user(p_user_id): Server-only first-admin bootstrap by auth user UUID
-- Preserves backward compatibility with Edge Function bootstrap-first-admin while enforcing V4 hardening.
CREATE OR REPLACE FUNCTION public.bootstrap_first_admin_for_user(p_user_id UUID)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
DECLARE
  v_jwt_role TEXT;
  v_target_uid UUID;
  v_norm_email TEXT;
  v_email_confirmed TIMESTAMPTZ;
  v_display_name TEXT;
  v_existing_seat_id UUID;
  v_existing_admin_count INTEGER;
BEGIN
  -- 1. Security check: Restrict execution strictly to service_role or direct database admin session
  v_jwt_role := COALESCE(current_setting('request.jwt.claim.role', true), '');
  IF NOT (
    v_jwt_role = 'service_role'
    OR (session_user IN ('postgres', 'supabase_admin') AND v_jwt_role = '')
  ) THEN
    RAISE EXCEPTION 'Security Exception: bootstrap_first_admin_for_user is restricted to service_role or database administrator.'
      USING ERRCODE = '42501';
  END IF;

  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'Target administrator user id is required'
      USING ERRCODE = '22023';
  END IF;

  -- 2. Fetch active, non-deleted, verified target user record from auth.users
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
      RAISE EXCEPTION 'Target user account missing or deleted in auth.users'
        USING ERRCODE = '42501';
    WHEN TOO_MANY_ROWS THEN
      RAISE EXCEPTION 'Ambiguous user records found for user id in auth.users'
        USING ERRCODE = '42501';
  END;

  IF v_norm_email = '' OR v_norm_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' THEN
    RAISE EXCEPTION 'Target user email is missing or invalid'
      USING ERRCODE = '22023';
  END IF;

  IF v_email_confirmed IS NULL THEN
    RAISE EXCEPTION 'Email verification required before bootstrapping administrator'
      USING ERRCODE = '42501';
  END IF;

  -- 3. Concurrency Control: Acquire EXCLUSIVE table lock on sarvex_admin_allowlist
  -- Serializes concurrent first-admin bootstrap calls across both email and UUID entrypoints.
  LOCK TABLE public.sarvex_admin_allowlist IN EXCLUSIVE MODE;

  -- 4. Idempotent check: Is this verified user already bound as an admin in sarvex_admin_allowlist?
  SELECT id INTO v_existing_seat_id
  FROM public.sarvex_admin_allowlist
  WHERE user_id = v_target_uid
    AND lower(trim(email)) = v_norm_email
  LIMIT 1;

  IF v_existing_seat_id IS NOT NULL THEN
    -- Synchronize non-authoritative profile cache only after confirmed allowlist presence
    INSERT INTO public.customer_profiles (owner_id, email, display_name, account_role)
    VALUES (v_target_uid, v_norm_email, v_display_name, 'admin')
    ON CONFLICT (owner_id) DO UPDATE
      SET account_role = 'admin',
          email = COALESCE(public.customer_profiles.email, EXCLUDED.email),
          display_name = COALESCE(NULLIF(trim(public.customer_profiles.display_name), ''), EXCLUDED.display_name);

    RETURN jsonb_build_object(
      'success', true,
      'already_admin', true,
      'email', v_norm_email,
      'message', 'This account already holds the initial administrator seat.'
    );
  END IF;

  -- 5. Enforce single-first-admin protection if any administrator seat already exists
  SELECT count(*) INTO v_existing_admin_count
  FROM public.sarvex_admin_allowlist;

  IF v_existing_admin_count > 0 THEN
    RETURN jsonb_build_object(
      'success', false,
      'already_admin', false,
      'error', 'First administrator setup is permanently closed because an administrator seat already exists.',
      'code', '42501'
    );
  END IF;

  -- 6. Insert verified target user into authoritative allowlist first
  INSERT INTO public.sarvex_admin_allowlist (id, user_id, email, created_at)
  VALUES (gen_random_uuid(), v_target_uid, v_norm_email, NOW());

  -- 7. Synchronize customer_profiles.account_role only after allowlist authorization succeeds
  INSERT INTO public.customer_profiles (owner_id, email, display_name, account_role)
  VALUES (v_target_uid, v_norm_email, v_display_name, 'admin')
  ON CONFLICT (owner_id) DO UPDATE
    SET account_role = 'admin',
        email = COALESCE(public.customer_profiles.email, EXCLUDED.email),
        display_name = COALESCE(NULLIF(trim(public.customer_profiles.display_name), ''), EXCLUDED.display_name);

  RETURN jsonb_build_object(
    'success', true,
    'already_admin', false,
    'email', v_norm_email,
    'message', 'The first SARVEX administrator seat was assigned.'
  );
END;
$$;

ALTER FUNCTION public.bootstrap_first_admin_for_user(UUID) OWNER TO postgres;

-- B. is_seller_shop_owner(check_shop_id): Server-side verified shop ownership AND approval enforcement
CREATE OR REPLACE FUNCTION public.is_seller_shop_owner(check_shop_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
  SELECT (
    auth.uid() IS NOT NULL
    AND check_shop_id IS NOT NULL
    AND EXISTS (
      SELECT 1 FROM public.seller_shops
      WHERE id = check_shop_id 
        AND owner_id = auth.uid()
        AND approval_status = 'approved'
    )
  ) OR public.is_sarvex_admin();
$$;

ALTER FUNCTION public.is_seller_shop_owner(UUID) OWNER TO postgres;

-- B2. is_approved_seller_shop(check_shop_id): Safe public helper for product discovery without exposing seller_shops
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
  );
$$;

ALTER FUNCTION public.is_approved_seller_shop(UUID) OWNER TO postgres;

-- C. has_verified_purchase(check_customer_id, check_product_id): Privacy-hardened purchase verification
CREATE OR REPLACE FUNCTION public.has_verified_purchase(check_customer_id UUID, check_product_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
DECLARE
  v_caller_uid UUID;
BEGIN
  IF check_customer_id IS NULL OR check_product_id IS NULL THEN
    RETURN FALSE;
  END IF;

  v_caller_uid := auth.uid();

  -- B3. is_payout_shop_owner(check_shop_id): Shop ownership check across any approval status (for payout ledger visibility)
  -- (Defined below after has_verified_purchase)

  -- Direct psql administrative session or service_role or Sarvex admin
  IF (session_user IN ('postgres', 'supabase_admin') AND NULLIF(current_setting('request.jwt.claim.role', true), '') IS NULL)
     OR current_setting('request.jwt.claim.role', true) = 'service_role'
     OR public.is_sarvex_admin() THEN
    NULL;
  ELSIF v_caller_uid IS NOT NULL AND v_caller_uid = check_customer_id THEN
    -- Normal authenticated caller verifying their own purchase
    NULL;
  ELSE
    -- Privacy protection: Reject caller attempting to probe another customer's purchases (Zero oracle leak)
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

-- D. order_has_seller_item(check_order_id UUID): Recursion-free approved seller order header check
CREATE OR REPLACE FUNCTION public.order_has_seller_item(check_order_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.order_items oi
    JOIN public.seller_shops s ON s.id = oi.seller_shop_id
    WHERE oi.order_id = check_order_id
      AND s.owner_id = auth.uid()
      AND s.approval_status = 'approved'
      AND auth.uid() IS NOT NULL
  );
$$;

ALTER FUNCTION public.order_has_seller_item(UUID) OWNER TO postgres;

-- E. is_order_customer(check_order_id UUID): Recursion-free customer order item check
CREATE OR REPLACE FUNCTION public.is_order_customer(check_order_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.orders
    WHERE id = check_order_id
      AND customer_id = auth.uid()
      AND auth.uid() IS NOT NULL
  );
$$;

ALTER FUNCTION public.is_order_customer(UUID) OWNER TO postgres;

-- F. is_payout_shop_owner(check_shop_id UUID): Recursion-free payout ledger shop ownership check
CREATE OR REPLACE FUNCTION public.is_payout_shop_owner(check_shop_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
  SELECT auth.uid() IS NOT NULL
    AND check_shop_id IS NOT NULL
    AND EXISTS (
      SELECT 1 FROM public.seller_shops
      WHERE id = check_shop_id AND owner_id = auth.uid()
    );
$$;

ALTER FUNCTION public.is_payout_shop_owner(UUID) OWNER TO postgres;

-- ============================================================================
-- 11. RECURSION-FREE IN-MEMORY VALIDATION TRIGGERS (OLD vs NEW)
-- ============================================================================

-- A. Trigger on customer_profiles: Prevent modifying account_role & ownership
CREATE OR REPLACE FUNCTION public.protect_customer_account_role()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
DECLARE
  v_is_admin BOOLEAN := FALSE;
  v_has_approved_shop BOOLEAN := FALSE;
BEGIN
  v_is_admin := public.is_sarvex_admin();

  IF TG_OP = 'INSERT' THEN
    -- Only permitted roles: 'customer', 'seller', 'admin'
    IF NEW.account_role NOT IN ('customer', 'seller', 'admin') OR NEW.account_role IS NULL THEN
      NEW.account_role := 'customer';
    END IF;

    -- Block self-granting admin on insert
    IF NEW.account_role = 'admin' AND NOT v_is_admin THEN
      NEW.account_role := 'customer';
    END IF;

    -- Block self-granting seller on insert without verified approved shop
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
    -- Validate permitted role values
    IF NEW.account_role NOT IN ('customer', 'seller', 'admin') THEN
      RAISE EXCEPTION 'Invalid account_role "%": permitted values are customer, seller, admin.', NEW.account_role;
    END IF;

    -- Prevent profile ownership transfer
    IF NEW.owner_id IS DISTINCT FROM OLD.owner_id AND NOT v_is_admin THEN
      RAISE EXCEPTION 'Security Exception: Profile ownership cannot be transferred.';
    END IF;

    -- Role transition checks for non-administrators
    IF NEW.account_role IS DISTINCT FROM OLD.account_role AND NOT v_is_admin THEN
      IF NEW.account_role = 'admin' THEN
        RAISE EXCEPTION 'Security Exception: Admin role cannot be acquired via profile update. Must claim via admin allowlist.';
      ELSIF NEW.account_role = 'seller' THEN
        SELECT EXISTS (
          SELECT 1 FROM public.seller_shops 
          WHERE owner_id = NEW.owner_id AND approval_status = 'approved'
        ) INTO v_has_approved_shop;

        IF NOT v_has_approved_shop THEN
          RAISE EXCEPTION 'Security Exception: Seller role requires an approved seller store.';
        END IF;
      ELSIF NEW.account_role = 'customer' THEN
        -- Allow demotion to customer
        NULL;
      ELSE
        RAISE EXCEPTION 'Security Exception: account_role modification is restricted to SARVEX Administrators.';
      END IF;
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

ALTER FUNCTION public.protect_customer_account_role() OWNER TO postgres;

DROP TRIGGER IF EXISTS trg_protect_customer_account_role ON public.customer_profiles;
CREATE TRIGGER trg_protect_customer_account_role
  BEFORE INSERT OR UPDATE ON public.customer_profiles
  FOR EACH ROW
  EXECUTE FUNCTION public.protect_customer_account_role();

-- B. Trigger on seller_shops: Block altering approval_status, owner_id, commission_rate, rating, and approved banking fields
CREATE OR REPLACE FUNCTION public.protect_seller_shop_status()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
BEGIN
  IF NOT public.is_sarvex_admin() THEN
    IF TG_OP = 'INSERT' THEN
      -- Force pending status, default platform commission (10%), 0.0 initial rating, and caller ownership on registration
      NEW.approval_status := 'pending';
      NEW.commission_rate := 10.0;
      NEW.rating := 0.0;
      NEW.owner_id := auth.uid();
      IF NEW.owner_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required to register a seller store.'
          USING ERRCODE = '42501';
      END IF;

    ELSIF TG_OP = 'UPDATE' THEN
      -- 1. Block changing approval_status
      IF NEW.approval_status IS DISTINCT FROM OLD.approval_status THEN
        RAISE EXCEPTION 'Security Exception: Only SARVEX administrators can alter shop approval_status.'
          USING ERRCODE = '42501';
      END IF;

      -- 2. Block transferring shop ownership
      IF NEW.owner_id IS DISTINCT FROM OLD.owner_id THEN
        RAISE EXCEPTION 'Security Exception: Shop ownership transfer is restricted to administrators.'
          USING ERRCODE = '42501';
      END IF;

      -- 3. Block modifying commission_rate
      IF NEW.commission_rate IS DISTINCT FROM OLD.commission_rate THEN
        RAISE EXCEPTION 'Security Exception: Sellers cannot modify their platform commission rate.'
          USING ERRCODE = '42501';
      END IF;

      -- 4. Block modifying seller rating directly
      IF NEW.rating IS DISTINCT FROM OLD.rating THEN
        RAISE EXCEPTION 'Security Exception: Sellers cannot alter shop rating.'
          USING ERRCODE = '42501';
      END IF;

      -- 5. Block tampering with verified banking/KYC info once approved or suspended
      IF OLD.approval_status IN ('approved', 'suspended') AND (
         NEW.bank_account IS DISTINCT FROM OLD.bank_account OR
         NEW.ifsc_code IS DISTINCT FROM OLD.ifsc_code OR
         NEW.upi_id IS DISTINCT FROM OLD.upi_id OR
         NEW.kyc_document_path IS DISTINCT FROM OLD.kyc_document_path
      ) THEN
        RAISE EXCEPTION 'Security Exception: Modifying verified banking payout or KYC details requires administrator review.'
          USING ERRCODE = '42501';
      END IF;
    END IF;
  END IF;
  NEW.updated_at := NOW();
  RETURN NEW;
END;
$$;

ALTER FUNCTION public.protect_seller_shop_status() OWNER TO postgres;

DROP TRIGGER IF EXISTS trg_protect_seller_shop_status ON public.seller_shops;
CREATE TRIGGER trg_protect_seller_shop_status
  BEFORE INSERT OR UPDATE ON public.seller_shops
  FOR EACH ROW
  EXECUTE FUNCTION public.protect_seller_shop_status();

-- B2. Privilege-isolated internal execution context for trusted order RPCs
-- Enforces postgres ownership and fail-closed catalog/policy/grant verification without dropping or altering mismatched data
DO $$
DECLARE
  v_postgres_oid OID;
  v_is_super BOOLEAN := FALSE;
  v_bad_role_privs TEXT;
  v_schema_oid OID;
  v_schema_owner_oid OID;
  v_schema_owner_name TEXT;
  v_schema_acl aclitem[];
  v_bad_def_acls TEXT;
  v_tbl_oid OID;
  v_relkind "char";
  v_relpersistence "char";
  v_relispartition BOOLEAN;
  v_tbl_owner_oid OID;
  v_tbl_owner_name TEXT;
  v_rls_enabled BOOLEAN;
  v_rls_forced BOOLEAN;
  v_tbl_acl aclitem[];
  v_bad_grantees TEXT;
  v_bad_col_grantees TEXT;
  v_bad_triggers TEXT;
  v_bad_rules TEXT;
  v_bad_inherits TEXT;
  v_pol_count INTEGER;
  v_col_count INTEGER;
  v_missing_cols TEXT;
  v_att_id SMALLINT;
  v_att_txid SMALLINT;
  v_att_op SMALLINT;
  v_att_order_id SMALLINT;
  v_att_item_id SMALLINT;
  v_op_check_count INTEGER := 0;
  v_op_bad_count INTEGER := 0;
  v_op_bad_details TEXT := '';
  v_extracted_ops TEXT[];
  v_op_literal_count INTEGER := 0;
  v_target_ops TEXT[] := ARRAY['cancel_order_item', 'cancel_order_stock', 'place_order'];
  v_has_op_bypass BOOLEAN;
  v_op_canonical TEXT;
  v_bad_constraints TEXT;
  v_pk_ind_oid OID;
  v_uq_ind_oid OID;
  v_bad_indexes TEXT;
  v_con_rec RECORD;
BEGIN
  -- 1. Verify required owning role "postgres" exists
  SELECT oid INTO v_postgres_oid
  FROM pg_catalog.pg_roles
  WHERE rolname = 'postgres';

  IF v_postgres_oid IS NULL THEN
    RAISE EXCEPTION 'Security Violation: Required owning role "postgres" does not exist.'
      USING ERRCODE = '42704';
  END IF;

  SELECT COALESCE(r.rolsuper, FALSE) INTO v_is_super
  FROM pg_catalog.pg_roles r
  WHERE r.rolname = current_user;

  -- M3. Inspect dangerous privileges or MEMBER/SET ROLE/inherited escalation on API-exposed Supabase roles
  -- Preserves legitimate Supabase configuration (e.g., service_role BYPASSRLS, authenticator -> anon/authenticated/service_role, supabase_admin)
  SELECT string_agg(DISTINCT bad_role, '; ')
  INTO v_bad_role_privs
  FROM (
    SELECT format('%I(rolsuper=%s,rolcreaterole=%s,rolcreatedb=%s,rolreplication=%s,rolbypassrls=%s,member_postgres=%s,member_read_all=%s,member_write_all=%s)',
      r.rolname,
      r.rolsuper,
      r.rolcreaterole,
      r.rolcreatedb,
      r.rolreplication,
      r.rolbypassrls,
      pg_has_role(r.oid, v_postgres_oid, 'MEMBER'),
      EXISTS (SELECT 1 FROM pg_catalog.pg_roles pr WHERE pr.rolname = 'pg_read_all_data' AND pg_has_role(r.oid, pr.oid, 'MEMBER')),
      EXISTS (SELECT 1 FROM pg_catalog.pg_roles pr WHERE pr.rolname = 'pg_write_all_data' AND pg_has_role(r.oid, pr.oid, 'MEMBER'))
    ) AS bad_role
    FROM pg_catalog.pg_roles r
    WHERE r.rolname IN ('anon', 'authenticated', 'service_role', 'authenticator')
      AND (
        r.rolsuper
        OR r.rolcreaterole
        OR r.rolcreatedb
        OR r.rolreplication
        OR (r.rolname <> 'service_role' AND r.rolbypassrls)
        OR pg_has_role(r.oid, v_postgres_oid, 'MEMBER')
        OR EXISTS (SELECT 1 FROM pg_catalog.pg_roles pr WHERE pr.rolname = 'pg_read_all_data' AND pg_has_role(r.oid, pr.oid, 'MEMBER'))
        OR EXISTS (SELECT 1 FROM pg_catalog.pg_roles pr WHERE pr.rolname = 'pg_write_all_data' AND pg_has_role(r.oid, pr.oid, 'MEMBER'))
      )
  ) s;

  IF v_bad_role_privs IS NOT NULL THEN
    RAISE EXCEPTION 'Security Violation: API-exposed role(s) hold dangerous privileges or inherited/SET ROLE memberships: %.', v_bad_role_privs
      USING ERRCODE = '42501';
  END IF;

  -- 2. Enforce private schema "sarvex_internal" creation & fail-closed postgres ownership (M1)
  SELECT n.oid, n.nspowner, n.nspacl
  INTO v_schema_oid, v_schema_owner_oid, v_schema_acl
  FROM pg_catalog.pg_namespace n
  WHERE n.nspname = 'sarvex_internal';

  IF v_schema_oid IS NULL THEN
    IF NOT (v_is_super OR current_user = 'postgres' OR pg_has_role(current_user, 'postgres', 'MEMBER')) THEN
      RAISE EXCEPTION 'Security Violation: Current role "%" lacks legitimate privileges to create schema sarvex_internal owned by postgres.', current_user
        USING ERRCODE = '42501';
    END IF;

    CREATE SCHEMA sarvex_internal AUTHORIZATION postgres;

    SELECT n.oid, n.nspowner, n.nspacl
    INTO v_schema_oid, v_schema_owner_oid, v_schema_acl
    FROM pg_catalog.pg_namespace n
    WHERE n.nspname = 'sarvex_internal';
  ELSE
    IF v_schema_owner_oid IS DISTINCT FROM v_postgres_oid THEN
      v_schema_owner_name := pg_catalog.pg_get_userbyid(v_schema_owner_oid);
      RAISE EXCEPTION 'Security Violation: Existing schema sarvex_internal is owned by "%" instead of postgres. Manual inspection required.',
        v_schema_owner_name
        USING ERRCODE = '42501';
    END IF;

    -- Fail closed if an existing schema had unexpected grants to non-postgres roles or PUBLIC
    SELECT string_agg(DISTINCT CASE WHEN grantee = 0 THEN 'PUBLIC' ELSE pg_catalog.pg_get_userbyid(grantee) END, ', ')
    INTO v_bad_grantees
    FROM pg_catalog.aclexplode(COALESCE(v_schema_acl, pg_catalog.acldefault('n', v_schema_owner_oid)))
    WHERE grantee = 0 OR grantee <> v_postgres_oid;

    IF v_bad_grantees IS NOT NULL THEN
      RAISE EXCEPTION 'Security Violation: Existing schema sarvex_internal has unexpected privilege grant(s) to: %.', v_bad_grantees
        USING ERRCODE = '42501';
    END IF;
  END IF;

  IF v_schema_owner_oid IS DISTINCT FROM v_postgres_oid THEN
    RAISE EXCEPTION 'Security Violation: Failed to enforce postgres ownership on schema sarvex_internal.'
      USING ERRCODE = '42501';
  END IF;

  REVOKE ALL ON SCHEMA sarvex_internal FROM PUBLIC, anon, authenticated, service_role;

  SELECT n.nspacl INTO v_schema_acl FROM pg_catalog.pg_namespace n WHERE n.oid = v_schema_oid;
  SELECT string_agg(DISTINCT CASE WHEN grantee = 0 THEN 'PUBLIC' ELSE pg_catalog.pg_get_userbyid(grantee) END, ', ')
  INTO v_bad_grantees
  FROM pg_catalog.aclexplode(COALESCE(v_schema_acl, pg_catalog.acldefault('n', v_schema_owner_oid)))
  WHERE grantee = 0 OR grantee <> v_postgres_oid;

  IF v_bad_grantees IS NOT NULL THEN
    RAISE EXCEPTION 'Security Violation: Schema sarvex_internal retains unexpected privilege grant(s) to: %.', v_bad_grantees
      USING ERRCODE = '42501';
  END IF;

  -- M2. Inspect pg_default_acl scoped strictly to sarvex_internal (leaves global/public defaults untouched)
  SELECT string_agg(
    DISTINCT format('defaclrole=%s objtype=%s grantee=%s',
      pg_catalog.pg_get_userbyid(d.defaclrole),
      d.defaclobjtype,
      CASE WHEN x.grantee = 0 THEN 'PUBLIC' ELSE pg_catalog.pg_get_userbyid(x.grantee) END
    ),
    '; '
  )
  INTO v_bad_def_acls
  FROM pg_catalog.pg_default_acl d
  CROSS JOIN LATERAL pg_catalog.aclexplode(d.defaclacl) x
  WHERE d.defaclnamespace = v_schema_oid
    AND (x.grantee = 0 OR x.grantee <> v_postgres_oid);

  IF v_bad_def_acls IS NOT NULL THEN
    RAISE EXCEPTION 'Security Violation: Schema sarvex_internal has unexpected pg_default_acl grant(s): %.', v_bad_def_acls
      USING ERRCODE = '42501';
  END IF;

  -- 3. Create or fail-closed verify sarvex_internal.order_rpc_context
  SELECT c.oid, c.relkind, c.relpersistence, c.relowner, c.relrowsecurity, c.relforcerowsecurity, c.relacl, c.relispartition
  INTO v_tbl_oid, v_relkind, v_relpersistence, v_tbl_owner_oid, v_rls_enabled, v_rls_forced, v_tbl_acl, v_relispartition
  FROM pg_catalog.pg_class c
  WHERE c.relnamespace = v_schema_oid
    AND c.relname = 'order_rpc_context';

  IF v_tbl_oid IS NULL THEN
    CREATE TABLE sarvex_internal.order_rpc_context (
      id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      txid BIGINT NOT NULL,
      backend_pid INTEGER NOT NULL,
      operation TEXT NOT NULL CHECK (operation IN ('place_order', 'cancel_order_stock', 'cancel_order_item')),
      order_id UUID NOT NULL,
      order_item_id UUID NOT NULL,
      product_id UUID,
      expected_stock_delta INTEGER,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
      UNIQUE (txid, operation, order_id, order_item_id)
    );

    ALTER TABLE sarvex_internal.order_rpc_context OWNER TO postgres;
    REVOKE ALL ON TABLE sarvex_internal.order_rpc_context FROM PUBLIC, anon, authenticated, service_role;
    ALTER TABLE sarvex_internal.order_rpc_context ENABLE ROW LEVEL SECURITY;
    ALTER TABLE sarvex_internal.order_rpc_context FORCE ROW LEVEL SECURITY;

    SELECT c.oid, c.relowner, c.relrowsecurity, c.relforcerowsecurity, c.relacl
    INTO v_tbl_oid, v_tbl_owner_oid, v_rls_enabled, v_rls_forced, v_tbl_acl
    FROM pg_catalog.pg_class c
    WHERE c.relnamespace = v_schema_oid
      AND c.relname = 'order_rpc_context';

    IF v_tbl_oid IS NULL OR v_tbl_owner_oid IS DISTINCT FROM v_postgres_oid OR NOT (v_rls_enabled AND v_rls_forced) THEN
      RAISE EXCEPTION 'Security Violation: Failed to enforce ownership or FORCE ROW LEVEL SECURITY on sarvex_internal.order_rpc_context.'
        USING ERRCODE = '42501';
    END IF;

    SELECT string_agg(DISTINCT CASE WHEN grantee = 0 THEN 'PUBLIC' ELSE pg_catalog.pg_get_userbyid(grantee) END, ', ')
    INTO v_bad_grantees
    FROM pg_catalog.aclexplode(COALESCE(v_tbl_acl, pg_catalog.acldefault('r', v_tbl_owner_oid)))
    WHERE grantee = 0 OR grantee <> v_postgres_oid;

    IF v_bad_grantees IS NOT NULL THEN
      RAISE EXCEPTION 'Security Violation: Newly created sarvex_internal.order_rpc_context has unexpected privilege grant(s) to: %.', v_bad_grantees
        USING ERRCODE = '42501';
    END IF;
  ELSE
    -- Existing object: Fail-closed catalog verification (never drops/recreates or wipes valid context rows)
    IF v_relkind <> 'r' OR v_relpersistence <> 'p' OR v_relispartition THEN
      RAISE EXCEPTION 'Security Violation: sarvex_internal.order_rpc_context must be a standalone permanent ordinary table (found relkind=%, relpersistence=%, relispartition=%).',
        v_relkind, v_relpersistence, v_relispartition
        USING ERRCODE = '42809';
    END IF;

    -- M5. Fail closed on unexpected table ownership (never transfer untrusted pre-existing table)
    IF v_tbl_owner_oid IS DISTINCT FROM v_postgres_oid THEN
      v_tbl_owner_name := pg_catalog.pg_get_userbyid(v_tbl_owner_oid);
      RAISE EXCEPTION 'Security Violation: Existing sarvex_internal.order_rpc_context is owned by "%" instead of postgres. Manual inspection required.',
        v_tbl_owner_name
        USING ERRCODE = '42501';
    END IF;

    -- M4. Reject unexpected non-internal triggers, rewrite rules, and inheritance relationships
    SELECT string_agg(t.tgname, ', ' ORDER BY t.tgname)
    INTO v_bad_triggers
    FROM pg_catalog.pg_trigger t
    WHERE t.tgrelid = v_tbl_oid
      AND NOT t.tgisinternal;

    IF v_bad_triggers IS NOT NULL THEN
      RAISE EXCEPTION 'Security Violation: Existing sarvex_internal.order_rpc_context has unexpected trigger(s): %.', v_bad_triggers
        USING ERRCODE = '42501';
    END IF;

    SELECT string_agg(rw.rulename, ', ' ORDER BY rw.rulename)
    INTO v_bad_rules
    FROM pg_catalog.pg_rewrite rw
    WHERE rw.ev_class = v_tbl_oid;

    IF v_bad_rules IS NOT NULL THEN
      RAISE EXCEPTION 'Security Violation: Existing sarvex_internal.order_rpc_context has unexpected rewrite rule(s): %.', v_bad_rules
        USING ERRCODE = '42501';
    END IF;

    SELECT string_agg(
      CASE WHEN i.inhrelid = v_tbl_oid THEN 'parent:' || i.inhparent::regclass::text
           ELSE 'child:' || i.inhrelid::regclass::text END,
      ', '
    )
    INTO v_bad_inherits
    FROM pg_catalog.pg_inherits i
    WHERE i.inhrelid = v_tbl_oid OR i.inhparent = v_tbl_oid;

    IF v_bad_inherits IS NOT NULL THEN
      RAISE EXCEPTION 'Security Violation: Existing sarvex_internal.order_rpc_context participates in table inheritance (%).', v_bad_inherits
        USING ERRCODE = '42501';
    END IF;

    IF NOT (v_rls_enabled AND v_rls_forced) THEN
      RAISE EXCEPTION 'Security Violation: Existing sarvex_internal.order_rpc_context must have RLS and FORCE ROW LEVEL SECURITY enabled (rls=%, force=%).',
        v_rls_enabled, v_rls_forced
        USING ERRCODE = '42501';
    END IF;

    SELECT count(*) INTO v_pol_count
    FROM pg_catalog.pg_policy p
    WHERE p.polrelid = v_tbl_oid;

    IF v_pol_count > 0 THEN
      RAISE EXCEPTION 'Security Violation: Existing sarvex_internal.order_rpc_context contains % unexpected RLS policy/policies.', v_pol_count
        USING ERRCODE = '42501';
    END IF;

    SELECT string_agg(DISTINCT CASE WHEN grantee = 0 THEN 'PUBLIC' ELSE pg_catalog.pg_get_userbyid(grantee) END, ', ')
    INTO v_bad_grantees
    FROM pg_catalog.aclexplode(COALESCE(v_tbl_acl, pg_catalog.acldefault('r', v_tbl_owner_oid)))
    WHERE grantee = 0 OR grantee <> v_postgres_oid;

    IF v_bad_grantees IS NOT NULL THEN
      RAISE EXCEPTION 'Security Violation: Existing sarvex_internal.order_rpc_context has unexpected privilege grant(s) to: %.', v_bad_grantees
        USING ERRCODE = '42501';
    END IF;

    -- M5. Inspect column-level ACLs (ignore NULL attacl; fail closed on explicit non-postgres/PUBLIC grants)
    SELECT string_agg(
      DISTINCT format('%I:%s', a.attname, CASE WHEN x.grantee = 0 THEN 'PUBLIC' ELSE pg_catalog.pg_get_userbyid(x.grantee) END),
      ', '
    )
    INTO v_bad_col_grantees
    FROM pg_catalog.pg_attribute a
    CROSS JOIN LATERAL pg_catalog.aclexplode(a.attacl) x
    WHERE a.attrelid = v_tbl_oid
      AND a.attnum > 0
      AND NOT a.attisdropped
      AND a.attacl IS NOT NULL
      AND (x.grantee = 0 OR x.grantee <> v_postgres_oid);

    IF v_bad_col_grantees IS NOT NULL THEN
      RAISE EXCEPTION 'Security Violation: Existing sarvex_internal.order_rpc_context has unexpected column-level privilege grant(s): %.', v_bad_col_grantees
        USING ERRCODE = '42501';
    END IF;

    -- M6. Verify exact 9-column structure, types, NOT NULL, generated/identity attributes, and pg_attrdef defaults
    SELECT count(*) INTO v_col_count
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = v_tbl_oid
      AND a.attnum > 0
      AND NOT a.attisdropped;

    SELECT string_agg(exp.col_name, ', ')
    INTO v_missing_cols
    FROM (
      VALUES
        ('id',                   'uuid',                     TRUE,  TRUE),
        ('txid',                 'bigint',                   TRUE,  FALSE),
        ('backend_pid',          'integer',                  TRUE,  FALSE),
        ('operation',            'text',                     TRUE,  FALSE),
        ('order_id',             'uuid',                     TRUE,  FALSE),
        ('order_item_id',        'uuid',                     TRUE,  FALSE),
        ('product_id',           'uuid',                     FALSE, FALSE),
        ('expected_stock_delta', 'integer',                  FALSE, FALSE),
        ('created_at',           'timestamp with time zone', TRUE,  TRUE)
    ) AS exp(col_name, col_type, col_notnull, exp_has_def)
    LEFT JOIN pg_catalog.pg_attribute a
      ON a.attrelid = v_tbl_oid
     AND a.attname = exp.col_name
     AND a.attnum > 0
     AND NOT a.attisdropped
    LEFT JOIN pg_catalog.pg_attrdef d
      ON d.adrelid = a.attrelid
     AND d.adnum = a.attnum
    WHERE a.attnum IS NULL
       OR pg_catalog.format_type(a.atttypid, a.atttypmod) <> exp.col_type
       OR a.attnotnull <> exp.col_notnull
       OR COALESCE(a.attgenerated::text, '') <> ''
       OR COALESCE(a.attidentity::text, '') <> ''
       OR a.atthasdef <> exp.exp_has_def
       OR (NOT exp.exp_has_def AND d.oid IS NOT NULL)
       OR (
         exp.exp_has_def AND (
           d.oid IS NULL
           OR (
             exp.col_name = 'id'
             AND lower(regexp_replace(pg_catalog.pg_get_expr(d.adbin, d.adrelid), '\s+', '', 'g'))
                 NOT IN ('gen_random_uuid()', 'pg_catalog.gen_random_uuid()', 'extensions.gen_random_uuid()')
           )
           OR (
             exp.col_name = 'created_at'
             AND lower(regexp_replace(pg_catalog.pg_get_expr(d.adbin, d.adrelid), '\s+', '', 'g'))
                 NOT IN ('now()', 'pg_catalog.now()', 'current_timestamp', 'transaction_timestamp()', 'pg_catalog.transaction_timestamp()')
           )
         )
       );

    IF v_col_count <> 9 OR v_missing_cols IS NOT NULL THEN
      RAISE EXCEPTION 'Catalog Mismatch: sarvex_internal.order_rpc_context columns or defaults failed verification (count=%, mismatched/missing=%).',
        v_col_count, COALESCE(v_missing_cols, 'none')
        USING ERRCODE = '42804';
    END IF;

    SELECT a.attnum INTO v_att_id       FROM pg_catalog.pg_attribute a WHERE a.attrelid = v_tbl_oid AND a.attname = 'id'            AND NOT a.attisdropped;
    SELECT a.attnum INTO v_att_txid     FROM pg_catalog.pg_attribute a WHERE a.attrelid = v_tbl_oid AND a.attname = 'txid'          AND NOT a.attisdropped;
    SELECT a.attnum INTO v_att_op       FROM pg_catalog.pg_attribute a WHERE a.attrelid = v_tbl_oid AND a.attname = 'operation'     AND NOT a.attisdropped;
    SELECT a.attnum INTO v_att_order_id FROM pg_catalog.pg_attribute a WHERE a.attrelid = v_tbl_oid AND a.attname = 'order_id'      AND NOT a.attisdropped;
    SELECT a.attnum INTO v_att_item_id  FROM pg_catalog.pg_attribute a WHERE a.attrelid = v_tbl_oid AND a.attname = 'order_item_id' AND NOT a.attisdropped;

    -- M7. Reject unexpected or deferrable constraints without rejecting PG18+ internal NOT NULL ('n') constraints
    SELECT string_agg(format('%I(%s)', c.conname, c.contype), ', ' ORDER BY c.conname)
    INTO v_bad_constraints
    FROM pg_catalog.pg_constraint c
    WHERE c.conrelid = v_tbl_oid
      AND (
        c.contype NOT IN ('p', 'c', 'u', 'n')
        OR c.condeferrable
        OR NOT c.convalidated
        OR (c.contype = 'p' AND c.conkey IS DISTINCT FROM ARRAY[v_att_id])
        OR (c.contype = 'c' AND c.conkey IS DISTINCT FROM ARRAY[v_att_op])
        OR (c.contype = 'u' AND c.conkey IS DISTINCT FROM ARRAY[v_att_txid, v_att_op, v_att_order_id, v_att_item_id])
      );

    IF v_bad_constraints IS NOT NULL THEN
      RAISE EXCEPTION 'Catalog Mismatch: sarvex_internal.order_rpc_context has unexpected or invalid constraint(s): %.', v_bad_constraints
        USING ERRCODE = '42804';
    END IF;

    -- Verify Primary Key on (id) and capture backing index OID
    SELECT c.conindid INTO v_pk_ind_oid
    FROM pg_catalog.pg_constraint c
    WHERE c.conrelid = v_tbl_oid
      AND c.contype = 'p'
      AND c.conkey = ARRAY[v_att_id]
    LIMIT 1;

    IF v_pk_ind_oid IS NULL OR v_pk_ind_oid = 0 THEN
      RAISE EXCEPTION 'Catalog Mismatch: sarvex_internal.order_rpc_context is missing expected PRIMARY KEY (id).'
        USING ERRCODE = '42804';
    END IF;

    -- Verify strictly one safe CHECK constraint on operation ('place_order', 'cancel_order_stock', 'cancel_order_item')
    FOR v_con_rec IN
      SELECT c.conname, pg_catalog.pg_get_constraintdef(c.oid) AS cdef
      FROM pg_catalog.pg_constraint c
      WHERE c.conrelid = v_tbl_oid
        AND c.contype = 'c'
        AND c.conkey = ARRAY[v_att_op]
    LOOP
      v_has_op_bypass := (
        v_con_rec.cdef ~* '\m(AND|OR|NOT|IS\s+NULL|IS\s+NOT\s+NULL|CASE|WHEN|THEN|ELSE|LIKE|ILIKE|SIMILAR|BETWEEN|COALESCE|NULLIF|TRUE|FALSE)\M'
        OR v_con_rec.cdef ~ '(!=|<>|[><~|!])'
      );

      IF v_has_op_bypass THEN
        v_op_bad_count := v_op_bad_count + 1;
        v_op_bad_details := v_op_bad_details || format('%I: disallowed operators in "%s"; ', v_con_rec.conname, v_con_rec.cdef);
        CONTINUE;
      END IF;

      SELECT array_agg(DISTINCT val ORDER BY val), count(*)
      INTO v_extracted_ops, v_op_literal_count
      FROM (
        SELECT (regexp_matches(v_con_rec.cdef, '''([^'']*)''', 'g'))[1] AS val
      ) s;

      v_op_canonical := v_con_rec.cdef;
      v_op_canonical := regexp_replace(v_op_canonical, '''[^'']*''', 'X', 'g');
      v_op_canonical := regexp_replace(v_op_canonical, '::\s*(pg_catalog\.)?(text|character\s+varying|varchar)\M(\s*\[\s*\])?', '', 'gi');
      v_op_canonical := regexp_replace(v_op_canonical, '[\s\(\)]+', '', 'g');

      IF v_op_literal_count = 3
         AND v_extracted_ops = v_target_ops
         AND v_op_canonical = 'CHECKoperation=ANYARRAY[X,X,X]' THEN
        v_op_check_count := v_op_check_count + 1;
      ELSE
        v_op_bad_count := v_op_bad_count + 1;
        v_op_bad_details := v_op_bad_details || format('%I: unexpected structure/values (%s, count=%s, canonical="%s"); ',
          v_con_rec.conname, COALESCE(v_extracted_ops::text, 'NULL'), v_op_literal_count, COALESCE(v_op_canonical, ''));
      END IF;
    END LOOP;

    IF v_op_bad_count > 0 OR v_op_check_count <> 1 THEN
      RAISE EXCEPTION 'Catalog Mismatch: sarvex_internal.order_rpc_context operation CHECK verification failed (valid=%, bad=%, details=%).',
        v_op_check_count, v_op_bad_count, v_op_bad_details
        USING ERRCODE = '42804';
    END IF;

    -- Verify UNIQUE constraint covering (txid, operation, order_id, order_item_id) and capture backing index OID
    SELECT c.conindid INTO v_uq_ind_oid
    FROM pg_catalog.pg_constraint c
    WHERE c.conrelid = v_tbl_oid
      AND c.contype = 'u'
      AND c.conkey = ARRAY[v_att_txid, v_att_op, v_att_order_id, v_att_item_id]
    LIMIT 1;

    IF v_uq_ind_oid IS NULL OR v_uq_ind_oid = 0 THEN
      RAISE EXCEPTION 'Catalog Mismatch: sarvex_internal.order_rpc_context is missing expected UNIQUE (txid, operation, order_id, order_item_id) constraint.'
        USING ERRCODE = '42804';
    END IF;

    -- Verify only PK and UNIQUE backing indexes exist on order_rpc_context (reject expression/partial/extra indexes)
    SELECT string_agg(idx_cls.relname, ', ' ORDER BY idx_cls.relname)
    INTO v_bad_indexes
    FROM pg_catalog.pg_index i
    JOIN pg_catalog.pg_class idx_cls ON idx_cls.oid = i.indexrelid
    WHERE i.indrelid = v_tbl_oid
      AND (
        i.indexrelid NOT IN (v_pk_ind_oid, v_uq_ind_oid)
        OR i.indexprs IS NOT NULL
        OR i.indpred IS NOT NULL
        OR NOT i.indisvalid
        OR NOT i.indisready
        OR NOT i.indislive
        OR NOT i.indisunique
      );

    IF v_bad_indexes IS NOT NULL THEN
      RAISE EXCEPTION 'Security Violation: sarvex_internal.order_rpc_context has unexpected or invalid index(es): %.', v_bad_indexes
        USING ERRCODE = '42501';
    END IF;
  END IF;
END $$;

-- C. Trigger on order_items: Sellers can ONLY alter item_status to permitted transitions
CREATE OR REPLACE FUNCTION public.protect_order_item_fields()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
DECLARE
  v_caller_uid UUID;
  v_shop_owner UUID;
  v_shop_status TEXT;
  v_ctx_id UUID;
  v_ctx_order_id UUID;
  v_ctx_item_id UUID;
BEGIN
  -- 1. Direct psql/CLI administrative session bypass
  IF session_user IN ('postgres', 'supabase_admin') 
     AND NULLIF(current_setting('request.jwt.claim.role', true), '') IS NULL THEN
    RETURN NEW;
  END IF;

  -- 2. Supabase internal service_role backend operations bypass
  IF current_setting('request.jwt.claim.role', true) = 'service_role' THEN
    RETURN NEW;
  END IF;

  -- 3. Sarvex Administrator bypass (Allowlist verified)
  IF public.is_sarvex_admin() THEN
    RETURN NEW;
  END IF;

  -- 3a. Authorized internal cancel_sarvex_order() RPC context (privilege-isolated table + relational proof)
  SELECT id, order_id, order_item_id
  INTO v_ctx_id, v_ctx_order_id, v_ctx_item_id
  FROM sarvex_internal.order_rpc_context
  WHERE txid = txid_current()
    AND backend_pid = pg_backend_pid()
    AND operation = 'cancel_order_item'
    AND order_id = OLD.order_id
    AND order_item_id = OLD.id
  LIMIT 1;

  IF v_ctx_id IS NOT NULL THEN
    IF (to_jsonb(NEW) - 'item_status') IS DISTINCT FROM (to_jsonb(OLD) - 'item_status') THEN
      RAISE EXCEPTION 'Security Exception: Internal cancellation can only modify item_status.'
        USING ERRCODE = '42501';
    END IF;

    IF NEW.item_status IS DISTINCT FROM 'cancelled' OR OLD.item_status = 'cancelled' THEN
      RAISE EXCEPTION 'Security Exception: Invalid order item cancellation state transition.'
        USING ERRCODE = '22023';
    END IF;

    IF NOT EXISTS (
      SELECT 1
      FROM public.orders o
      WHERE o.id = OLD.order_id
        AND (
          public.is_sarvex_admin()
          OR (
            auth.uid() IS NOT NULL
            AND o.customer_id = auth.uid()
            AND o.status IN ('placed', 'confirmed')
            AND OLD.item_status IN ('placed', 'confirmed')
          )
        )
    ) THEN
      RAISE EXCEPTION 'Unauthorized: Order item is not eligible for customer cancellation.'
        USING ERRCODE = '42501';
    END IF;

    RETURN NEW;
  END IF;

  -- 4. Authenticated caller check (fails closed for anonymous callers)
  v_caller_uid := auth.uid();
  IF v_caller_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required to update order items'
      USING ERRCODE = '42501';
  END IF;

  -- 5. Deadlock mitigation: Acquire row lock on seller_shops with FOR SHARE NOWAIT
  -- Prevents circular deadlock with concurrent admin suspension transactions
  BEGIN
    SELECT owner_id, approval_status
    INTO v_shop_owner, v_shop_status
    FROM public.seller_shops
    WHERE id = OLD.seller_shop_id
    FOR SHARE NOWAIT;
  EXCEPTION
    WHEN lock_not_available THEN
      RAISE EXCEPTION 'Seller shop record is currently being updated by platform administration. Please retry shortly.'
        USING ERRCODE = '55P03';
  END;

  -- 6. Verify seller ownership using verified owner_id column
  IF v_shop_owner IS NULL OR v_shop_owner != v_caller_uid THEN
    RAISE EXCEPTION 'Unauthorized: You do not own the shop associated with this order item'
      USING ERRCODE = '42501';
  END IF;

  -- 7. Verify shop approval status
  IF v_shop_status != 'approved' THEN
    RAISE EXCEPTION 'Forbidden: Seller shop is currently %, order items cannot be updated', v_shop_status
      USING ERRCODE = '42501';
  END IF;

  -- 8. Dynamic JSONB column immutability: sellers may ONLY modify item_status
  -- Automatically protects all current and future schema columns against unauthorized mutation
  IF (to_jsonb(NEW) - 'item_status') IS DISTINCT FROM (to_jsonb(OLD) - 'item_status') THEN
    RAISE EXCEPTION 'Security Exception: Sellers are restricted to modifying item_status only. All item details, pricing, product and order references are immutable.'
      USING ERRCODE = '42501';
  END IF;

  -- 9. Explicit NULL check for item_status (prevents three-valued logic bypass)
  IF NEW.item_status IS NULL THEN
    RAISE EXCEPTION 'Security Exception: Order item status cannot be NULL.'
      USING ERRCODE = '23502';
  END IF;

  -- If status is identical, allow without transition error
  IF NEW.item_status = OLD.item_status THEN
    RETURN NEW;
  END IF;

  -- 10. Strict seller status transition state machine
  -- Permitted seller transitions:
  --   placed -> confirmed
  --   placed -> cancelled
  --   confirmed -> packed
  --   confirmed -> shipped
  --   confirmed -> cancelled
  --   packed -> shipped
  --   packed -> cancelled
  -- All other transitions (including to/from out_for_delivery, delivered) are restricted to admin/logistics
  IF OLD.item_status = 'placed' AND NEW.item_status IN ('confirmed', 'cancelled') THEN
    RETURN NEW;
  ELSIF OLD.item_status = 'confirmed' AND NEW.item_status IN ('packed', 'shipped', 'cancelled') THEN
    RETURN NEW;
  ELSIF OLD.item_status = 'packed' AND NEW.item_status IN ('shipped', 'cancelled') THEN
    RETURN NEW;
  ELSE
    RAISE EXCEPTION 'Invalid status transition by seller: cannot transition from % to %', 
      OLD.item_status, NEW.item_status
      USING ERRCODE = '22023';
  END IF;
END;
$$;

ALTER FUNCTION public.protect_order_item_fields() OWNER TO postgres;

DROP TRIGGER IF EXISTS trg_protect_order_item_fields ON public.order_items;
CREATE TRIGGER trg_protect_order_item_fields
  BEFORE UPDATE ON public.order_items
  FOR EACH ROW
  EXECUTE FUNCTION public.protect_order_item_fields();

-- D. Trigger on products: Protect system-controlled fields (rating, rating_count, is_featured, badge) & shop assignment
CREATE OR REPLACE FUNCTION public.protect_product_fields()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
DECLARE
  v_ctx_id UUID;
  v_ctx_op TEXT;
  v_ctx_order_id UUID;
  v_ctx_item_id UUID;
  v_ctx_delta INTEGER;
BEGIN
  -- 1. Direct psql/CLI administrative session, service_role or Sarvex admin bypass
  IF (session_user IN ('postgres', 'supabase_admin') AND NULLIF(current_setting('request.jwt.claim.role', true), '') IS NULL)
     OR current_setting('request.jwt.claim.role', true) = 'service_role'
     OR public.is_sarvex_admin() THEN
    RETURN NEW;
  END IF;

  -- 2. Seller operations
  IF TG_OP = 'INSERT' THEN
    -- Enforce initial system baselines
    NEW.rating := 0.0;
    NEW.rating_count := 0;
    NEW.is_featured := FALSE;
    NEW.badge := NULL;
    NEW.created_at := NOW();
    NEW.updated_at := NOW();

    -- Verify seller ownership and approval
    IF NOT public.is_seller_shop_owner(NEW.seller_shop_id) THEN
      RAISE EXCEPTION 'Security Exception: Cannot create products for a shop you do not own or an unapproved shop.'
        USING ERRCODE = '42501';
    END IF;

  ELSIF TG_OP = 'UPDATE' THEN
    -- Immutable identifiers and timestamps
    NEW.id := OLD.id;
    NEW.created_at := OLD.created_at;

    -- Relational proof of authorization: If rating or rating_count changed, verify against public.reviews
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
          -- Valid authoritative update from review sync
          NULL;
        ELSE
          RAISE EXCEPTION 'Security Exception: Product rating and rating_count can only be updated to match verified review aggregates.'
            USING ERRCODE = '42501';
        END IF;
      END;
    END IF;

    -- If other fields changed, check authorized internal RPC context before seller ownership & immutability checks
    IF (to_jsonb(NEW) - 'rating' - 'rating_count' - 'updated_at') IS DISTINCT FROM (to_jsonb(OLD) - 'rating' - 'rating_count' - 'updated_at') THEN
      SELECT id, operation, order_id, order_item_id, expected_stock_delta
      INTO v_ctx_id, v_ctx_op, v_ctx_order_id, v_ctx_item_id, v_ctx_delta
      FROM sarvex_internal.order_rpc_context
      WHERE txid = txid_current()
        AND backend_pid = pg_backend_pid()
        AND operation IN ('place_order', 'cancel_order_stock')
        AND product_id = OLD.id
      LIMIT 1;

      IF v_ctx_id IS NOT NULL THEN
        IF (to_jsonb(NEW) - 'stock_quantity' - 'updated_at') IS DISTINCT FROM (to_jsonb(OLD) - 'stock_quantity' - 'updated_at') THEN
          RAISE EXCEPTION 'Security Exception: Internal order RPC can only modify product stock_quantity.'
            USING ERRCODE = '42501';
        END IF;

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
              AND (o.customer_id = auth.uid() OR public.is_sarvex_admin())
          ) THEN
            RAISE EXCEPTION 'Security Exception: Checkout stock deduction failed relational order verification.'
              USING ERRCODE = '42501';
          END IF;
        ELSIF v_ctx_op = 'cancel_order_stock' THEN
          IF v_ctx_delta <= 0 OR NOT EXISTS (
            SELECT 1
            FROM public.order_items oi
            JOIN public.orders o ON o.id = oi.order_id
            WHERE oi.id = v_ctx_item_id
              AND oi.order_id = v_ctx_order_id
              AND oi.product_id = OLD.id
              AND oi.quantity = v_ctx_delta
              AND oi.item_status <> 'cancelled'
              AND (
                public.is_sarvex_admin()
                OR (
                  auth.uid() IS NOT NULL
                  AND o.customer_id = auth.uid()
                  AND o.status IN ('placed', 'confirmed')
                  AND oi.item_status IN ('placed', 'confirmed')
                )
              )
          ) THEN
            RAISE EXCEPTION 'Security Exception: Cancellation stock restoration failed relational order verification.'
              USING ERRCODE = '42501';
          END IF;
        ELSE
          RAISE EXCEPTION 'Security Exception: Unrecognized internal product operation.'
            USING ERRCODE = '42501';
        END IF;

        NEW.updated_at := NOW();
        RETURN NEW;
      END IF;

      -- Verify seller ownership
      IF NOT public.is_seller_shop_owner(OLD.seller_shop_id) THEN
        RAISE EXCEPTION 'Security Exception: Cannot modify products belonging to another seller.'
          USING ERRCODE = '42501';
      END IF;

      -- Block moving product to another shop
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
    END IF;

    NEW.updated_at := NOW();
  END IF;

  RETURN NEW;
END;
$$;

ALTER FUNCTION public.protect_product_fields() OWNER TO postgres;

DROP TRIGGER IF EXISTS trg_protect_product_fields ON public.products;
CREATE TRIGGER trg_protect_product_fields
  BEFORE INSERT OR UPDATE ON public.products
  FOR EACH ROW
  EXECUTE FUNCTION public.protect_product_fields();

-- E. Trigger on reviews: Strict customer, product & verified buyer integrity
CREATE OR REPLACE FUNCTION public.protect_and_verify_review()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    -- Force customer_id from authenticated session
    NEW.customer_id := auth.uid();
    IF NEW.customer_id IS NULL THEN
      RAISE EXCEPTION 'Authentication required to post a review.';
    END IF;

    -- Block sellers from reviewing products belonging to their own store
    IF EXISTS (
      SELECT 1 FROM public.products p
      JOIN public.seller_shops s ON s.id = p.seller_shop_id
      WHERE p.id = NEW.product_id AND s.owner_id = NEW.customer_id
    ) AND NOT public.is_sarvex_admin() THEN
      RAISE EXCEPTION 'Security Exception: Sellers are prohibited from reviewing products from their own store.'
        USING ERRCODE = '42501';
    END IF;

    -- Compute verified buyer status strictly from database orders
    NEW.is_verified_buyer := public.has_verified_purchase(NEW.customer_id, NEW.product_id);
    IF NOT NEW.is_verified_buyer AND NOT public.is_sarvex_admin() THEN
      RAISE EXCEPTION 'Only verified purchasers with a delivered order can review this product.';
    END IF;
    NEW.helpful_count := 0;

  ELSIF TG_OP = 'UPDATE' THEN
    IF NOT public.is_sarvex_admin() THEN
      IF NEW.customer_id IS DISTINCT FROM OLD.customer_id OR 
         NEW.product_id IS DISTINCT FROM OLD.product_id OR 
         NEW.is_verified_buyer IS DISTINCT FROM OLD.is_verified_buyer THEN
        RAISE EXCEPTION 'Security Exception: Immutable review fields cannot be altered.';
      END IF;

      -- Helpful count can ONLY be modified if it matches the authoritative review_helpful_votes table count, or if admin
      IF NEW.helpful_count IS DISTINCT FROM OLD.helpful_count THEN
        IF NOT public.is_sarvex_admin() THEN
          -- Relational proof of authorization: count must match authoritative review_helpful_votes table exactly
          IF NEW.helpful_count != (SELECT count(*) FROM public.review_helpful_votes WHERE review_id = NEW.id) THEN
            NEW.helpful_count := OLD.helpful_count;
          END IF;
        END IF;
      END IF;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

ALTER FUNCTION public.protect_and_verify_review() OWNER TO postgres;

DROP TRIGGER IF EXISTS trg_protect_and_verify_review ON public.reviews;
CREATE TRIGGER trg_protect_and_verify_review
  BEFORE INSERT OR UPDATE ON public.reviews
  FOR EACH ROW
  EXECUTE FUNCTION public.protect_and_verify_review();

-- E. Trigger on reviews: Genuine average rating & count calculation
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
    -- Concurrency Serialization: Lock target product row to serialize concurrent review aggregation
    PERFORM 1 FROM public.products WHERE id = target_product_id FOR UPDATE;

    SELECT COALESCE(ROUND(AVG(rating)::numeric, 1), 0.0), COUNT(*)
    INTO avg_score, rev_count
    FROM public.reviews
    WHERE product_id = target_product_id;

    UPDATE public.products
    SET rating = avg_score, rating_count = rev_count, updated_at = NOW()
    WHERE id = target_product_id;
  END IF;

  -- Recompute for OLD product if product reference changed on UPDATE
  IF TG_OP = 'UPDATE' AND OLD.product_id IS DISTINCT FROM NEW.product_id AND OLD.product_id IS NOT NULL THEN
    PERFORM 1 FROM public.products WHERE id = OLD.product_id FOR UPDATE;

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

DROP TRIGGER IF EXISTS trg_sync_product_reviews ON public.reviews;
CREATE TRIGGER trg_sync_product_reviews
  AFTER INSERT OR DELETE OR UPDATE OF rating, product_id ON public.reviews
  FOR EACH ROW
  EXECUTE FUNCTION public.sync_product_review_stats();

-- F. Trigger on review_helpful_votes: Synchronize reviews.helpful_count atomically without custom GUCs
CREATE OR REPLACE FUNCTION public.sync_review_helpful_count()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    PERFORM 1 FROM public.reviews WHERE id = NEW.review_id FOR UPDATE;
    UPDATE public.reviews
    SET helpful_count = helpful_count + 1
    WHERE id = NEW.review_id;
  ELSIF TG_OP = 'DELETE' THEN
    PERFORM 1 FROM public.reviews WHERE id = OLD.review_id FOR UPDATE;
    UPDATE public.reviews
    SET helpful_count = GREATEST(0, helpful_count - 1)
    WHERE id = OLD.review_id;
  END IF;
  RETURN NULL;
END;
$$;

ALTER FUNCTION public.sync_review_helpful_count() OWNER TO postgres;

DROP TRIGGER IF EXISTS trg_sync_review_helpful_count ON public.review_helpful_votes;
CREATE TRIGGER trg_sync_review_helpful_count
  AFTER INSERT OR DELETE ON public.review_helpful_votes
  FOR EACH ROW
  EXECUTE FUNCTION public.sync_review_helpful_count();

-- G. Trigger on order_items: Multi-vendor aggregate parent order status synchronization
CREATE OR REPLACE FUNCTION public.sync_parent_order_status()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
DECLARE
  v_order_id UUID;
  v_total_count INTEGER;
  v_delivered_count INTEGER;
  v_out_for_delivery_count INTEGER;
  v_shipped_count INTEGER;
  v_packed_count INTEGER;
  v_confirmed_count INTEGER;
  v_cancelled_count INTEGER;
  v_new_status TEXT;
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_order_id := OLD.order_id;
  ELSE
    v_order_id := NEW.order_id;
  END IF;

  IF v_order_id IS NULL THEN
    RETURN NULL;
  END IF;

  -- Concurrency Serialization: Lock parent order row to serialize concurrent order item updates
  PERFORM 1 FROM public.orders WHERE id = v_order_id FOR UPDATE;

  -- Compute counts of distinct item statuses for this parent order
  SELECT 
    COUNT(*),
    COUNT(*) FILTER (WHERE item_status = 'delivered'),
    COUNT(*) FILTER (WHERE item_status = 'out_for_delivery'),
    COUNT(*) FILTER (WHERE item_status = 'shipped'),
    COUNT(*) FILTER (WHERE item_status = 'packed'),
    COUNT(*) FILTER (WHERE item_status = 'confirmed'),
    COUNT(*) FILTER (WHERE item_status = 'cancelled')
  INTO 
    v_total_count,
    v_delivered_count,
    v_out_for_delivery_count,
    v_shipped_count,
    v_packed_count,
    v_confirmed_count,
    v_cancelled_count
  FROM public.order_items
  WHERE order_id = v_order_id;

  IF v_total_count = 0 THEN
    RETURN NULL;
  END IF;

  -- Multi-vendor rollup state machine:
  IF v_cancelled_count = v_total_count THEN
    v_new_status := 'cancelled';
  ELSIF (v_total_count - v_cancelled_count) > 0 AND v_delivered_count = (v_total_count - v_cancelled_count) THEN
    v_new_status := 'delivered';
  ELSIF (v_delivered_count + v_out_for_delivery_count) = (v_total_count - v_cancelled_count) AND (v_total_count - v_cancelled_count) > 0 THEN
    v_new_status := 'out_for_delivery';
  ELSIF (v_delivered_count + v_out_for_delivery_count + v_shipped_count) = (v_total_count - v_cancelled_count) AND (v_total_count - v_cancelled_count) > 0 THEN
    v_new_status := 'shipped';
  ELSIF (v_delivered_count + v_out_for_delivery_count + v_shipped_count + v_packed_count) = (v_total_count - v_cancelled_count) AND (v_total_count - v_cancelled_count) > 0 THEN
    v_new_status := 'packed';
  ELSIF (v_delivered_count + v_out_for_delivery_count + v_shipped_count + v_packed_count + v_confirmed_count) = (v_total_count - v_cancelled_count) AND (v_total_count - v_cancelled_count) > 0 THEN
    v_new_status := 'confirmed';
  ELSE
    v_new_status := 'placed';
  END IF;

  UPDATE public.orders
  SET status = v_new_status, updated_at = NOW()
  WHERE id = v_order_id AND status IS DISTINCT FROM v_new_status;

  -- Handle re-parenting if item was moved to a different order on UPDATE
  IF TG_OP = 'UPDATE' AND OLD.order_id IS DISTINCT FROM NEW.order_id AND OLD.order_id IS NOT NULL THEN
    PERFORM 1 FROM public.orders WHERE id = OLD.order_id FOR UPDATE;

    SELECT 
      COUNT(*),
      COUNT(*) FILTER (WHERE item_status = 'delivered'),
      COUNT(*) FILTER (WHERE item_status = 'out_for_delivery'),
      COUNT(*) FILTER (WHERE item_status = 'shipped'),
      COUNT(*) FILTER (WHERE item_status = 'packed'),
      COUNT(*) FILTER (WHERE item_status = 'confirmed'),
      COUNT(*) FILTER (WHERE item_status = 'cancelled')
    INTO 
      v_total_count,
      v_delivered_count,
      v_out_for_delivery_count,
      v_shipped_count,
      v_packed_count,
      v_confirmed_count,
      v_cancelled_count
    FROM public.order_items
    WHERE order_id = OLD.order_id;

    IF v_total_count > 0 THEN
      IF v_cancelled_count = v_total_count THEN
        v_new_status := 'cancelled';
      ELSIF (v_total_count - v_cancelled_count) > 0 AND v_delivered_count = (v_total_count - v_cancelled_count) THEN
        v_new_status := 'delivered';
      ELSIF (v_delivered_count + v_out_for_delivery_count) = (v_total_count - v_cancelled_count) AND (v_total_count - v_cancelled_count) > 0 THEN
        v_new_status := 'out_for_delivery';
      ELSIF (v_delivered_count + v_out_for_delivery_count + v_shipped_count) = (v_total_count - v_cancelled_count) AND (v_total_count - v_cancelled_count) > 0 THEN
        v_new_status := 'shipped';
      ELSIF (v_delivered_count + v_out_for_delivery_count + v_shipped_count + v_packed_count) = (v_total_count - v_cancelled_count) AND (v_total_count - v_cancelled_count) > 0 THEN
        v_new_status := 'packed';
      ELSIF (v_delivered_count + v_out_for_delivery_count + v_shipped_count + v_packed_count + v_confirmed_count) = (v_total_count - v_cancelled_count) AND (v_total_count - v_cancelled_count) > 0 THEN
        v_new_status := 'confirmed';
      ELSE
        v_new_status := 'placed';
      END IF;

      UPDATE public.orders
      SET status = v_new_status, updated_at = NOW()
      WHERE id = OLD.order_id AND status IS DISTINCT FROM v_new_status;
    END IF;
  END IF;

  RETURN NULL;
END;
$$;

ALTER FUNCTION public.sync_parent_order_status() OWNER TO postgres;

DROP TRIGGER IF EXISTS trg_sync_parent_order_status ON public.order_items;
CREATE TRIGGER trg_sync_parent_order_status
  AFTER INSERT OR DELETE OR UPDATE OF item_status, order_id ON public.order_items
  FOR EACH ROW
  EXECUTE FUNCTION public.sync_parent_order_status();

-- H. Trigger on customer_addresses: Enforce owner immutability & single default address
CREATE OR REPLACE FUNCTION public.protect_customer_address()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
BEGIN
  IF NOT public.is_sarvex_admin() THEN
    IF TG_OP = 'INSERT' THEN
      NEW.owner_id := auth.uid();
      IF NEW.owner_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required to save a delivery address.' USING ERRCODE = '42501';
      END IF;
    ELSIF TG_OP = 'UPDATE' THEN
      IF NEW.owner_id IS DISTINCT FROM OLD.owner_id THEN
        RAISE EXCEPTION 'Address ownership cannot be transferred.' USING ERRCODE = '42501';
      END IF;
    END IF;
  END IF;

  IF NEW.is_default = TRUE THEN
    UPDATE public.customer_addresses
    SET is_default = FALSE
    WHERE owner_id = NEW.owner_id AND id IS DISTINCT FROM NEW.id AND is_default = TRUE;
  END IF;

  NEW.updated_at := NOW();
  RETURN NEW;
END;
$$;

ALTER FUNCTION public.protect_customer_address() OWNER TO postgres;

DROP TRIGGER IF EXISTS trg_protect_customer_address ON public.customer_addresses;
CREATE TRIGGER trg_protect_customer_address
  BEFORE INSERT OR UPDATE ON public.customer_addresses
  FOR EACH ROW
  EXECUTE FUNCTION public.protect_customer_address();

-- I. Trigger on seller_payouts: Enforce admin-only mutations & consistent net payout
CREATE OR REPLACE FUNCTION public.protect_seller_payouts()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
BEGIN
  IF NOT public.is_sarvex_admin() THEN
    RAISE EXCEPTION 'Security Exception: Only SARVEX administrators can create or modify seller payout records.'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.net_payable IS DISTINCT FROM GREATEST(0, ROUND((NEW.gross_amount - NEW.commission_amount)::numeric, 2)) THEN
    NEW.net_payable := GREATEST(0, ROUND((NEW.gross_amount - NEW.commission_amount)::numeric, 2));
  END IF;

  IF NEW.payout_status = 'settled' AND NEW.settled_at IS NULL THEN
    NEW.settled_at := NOW();
  END IF;

  IF TG_OP = 'INSERT' AND NEW.created_by IS NULL THEN
    NEW.created_by := auth.uid();
  END IF;

  NEW.updated_at := NOW();
  RETURN NEW;
END;
$$;

ALTER FUNCTION public.protect_seller_payouts() OWNER TO postgres;

DROP TRIGGER IF EXISTS trg_protect_seller_payouts ON public.seller_payouts;
CREATE TRIGGER trg_protect_seller_payouts
  BEFORE INSERT OR UPDATE ON public.seller_payouts
  FOR EACH ROW
  EXECUTE FUNCTION public.protect_seller_payouts();

-- J. Trigger on admin_audit_logs: Strictly append-only immutability
CREATE OR REPLACE FUNCTION public.prevent_audit_log_mutation()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'Security Exception: Admin audit logs are immutable and cannot be modified or deleted.'
    USING ERRCODE = '42501';
END;
$$;

ALTER FUNCTION public.prevent_audit_log_mutation() OWNER TO postgres;

DROP TRIGGER IF EXISTS trg_prevent_audit_log_mutation ON public.admin_audit_logs;
CREATE TRIGGER trg_prevent_audit_log_mutation
  BEFORE UPDATE OR DELETE ON public.admin_audit_logs
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_audit_log_mutation();

-- K. Automated Admin Audit Triggers for sensitive marketplace governance operations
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
       AND NEW.commission_rate IS NOT DISTINCT FROM OLD.commission_rate THEN
      RETURN NULL;
    END IF;
    v_action := CASE
      WHEN NEW.approval_status IS DISTINCT FROM OLD.approval_status THEN 'seller_status_changed'
      ELSE 'seller_commission_changed'
    END;
    v_target_id := NEW.id::text;
    v_details := jsonb_build_object(
      'shop_name', NEW.shop_name,
      'old_status', OLD.approval_status,
      'new_status', NEW.approval_status,
      'old_commission', OLD.commission_rate,
      'new_commission', NEW.commission_rate
    );
  ELSIF TG_TABLE_NAME = 'products' THEN
    IF TG_OP = 'UPDATE' AND NEW.is_featured IS NOT DISTINCT FROM OLD.is_featured AND NEW.badge IS NOT DISTINCT FROM OLD.badge THEN
      RETURN NULL;
    END IF;
    v_action := CASE WHEN TG_OP = 'DELETE' THEN 'product_deleted' ELSE 'product_moderated' END;
    v_target_id := COALESCE(NEW.id, OLD.id)::text;
    v_details := jsonb_build_object(
      'product_name', COALESCE(NEW.product_name, OLD.product_name),
      'badge', COALESCE(NEW.badge, OLD.badge),
      'is_featured', COALESCE(NEW.is_featured, OLD.is_featured)
    );
  ELSIF TG_TABLE_NAME IN ('categories', 'banners', 'seller_payouts') THEN
    v_action := TG_TABLE_NAME || '_' || lower(TG_OP);
    v_target_id := CASE
      WHEN TG_TABLE_NAME = 'categories' THEN COALESCE(NEW.id, OLD.id)::text
      ELSE COALESCE(NEW.id, OLD.id)::text
    END;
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

DROP TRIGGER IF EXISTS trg_audit_seller_shops ON public.seller_shops;
CREATE TRIGGER trg_audit_seller_shops
  AFTER UPDATE ON public.seller_shops
  FOR EACH ROW
  EXECUTE FUNCTION public.log_admin_governance_action();

DROP TRIGGER IF EXISTS trg_audit_products ON public.products;
CREATE TRIGGER trg_audit_products
  AFTER UPDATE OR DELETE ON public.products
  FOR EACH ROW
  EXECUTE FUNCTION public.log_admin_governance_action();

DROP TRIGGER IF EXISTS trg_audit_categories ON public.categories;
CREATE TRIGGER trg_audit_categories
  AFTER INSERT OR UPDATE OR DELETE ON public.categories
  FOR EACH ROW
  EXECUTE FUNCTION public.log_admin_governance_action();

DROP TRIGGER IF EXISTS trg_audit_banners ON public.banners;
CREATE TRIGGER trg_audit_banners
  AFTER INSERT OR UPDATE OR DELETE ON public.banners
  FOR EACH ROW
  EXECUTE FUNCTION public.log_admin_governance_action();

DROP TRIGGER IF EXISTS trg_audit_seller_payouts ON public.seller_payouts;
CREATE TRIGGER trg_audit_seller_payouts
  AFTER INSERT OR UPDATE ON public.seller_payouts
  FOR EACH ROW
  EXECUTE FUNCTION public.log_admin_governance_action();

-- ============================================================================
-- 12. HARDENED TRANSACTIONAL CHECKOUT RPC
-- Authenticated COD only, seller approval check, collision-resistant code,
-- grouped item quantities, deterministic row locking, and server-side pricing.
-- ============================================================================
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
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
DECLARE
  v_order_id UUID := gen_random_uuid();
  v_order_code TEXT;
  v_customer_id UUID;
  v_lock_time TIMESTAMPTZ;
  v_recent_orders_count INTEGER := 0;
  v_calculated_total NUMERIC := 0;
  v_unit_price NUMERIC;
  v_item_subtotal NUMERIC;
  v_commission_rate NUMERIC;
  v_commission_amount NUMERIC;
  v_seller_payable NUMERIC;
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
  -- 1. Authentication check: Mandatory authenticated checkout
  v_customer_id := auth.uid();
  IF v_customer_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required: You must be logged in with a SARVEX account to place an order.';
  END IF;

  -- 1a. Idempotency & Replay Protection (when idempotency key is provided)
  IF p_idempotency_key IS NOT NULL AND TRIM(p_idempotency_key) != '' THEN
    v_clean_key := TRIM(p_idempotency_key);
    IF LENGTH(v_clean_key) > 128 THEN
      RAISE EXCEPTION 'Idempotency key must not exceed 128 characters.';
    END IF;

    -- Compute deterministic SHA-256 payload fingerprint
    v_payload_hash := pg_catalog.encode(
      pg_catalog.sha256(
        pg_catalog.convert_to(
          TRIM(p_customer_name) || '|' ||
          TRIM(p_customer_phone) || '|' ||
          COALESCE(TRIM(p_customer_email), '') || '|' ||
          TRIM(p_shipping_address) || '|' ||
          TRIM(p_city) || '|' ||
          TRIM(p_state) || '|' ||
          TRIM(p_pincode) || '|' ||
          p_items::text,
          'UTF8'
        )
      ),
      'hex'
    );

    -- Serialize checkout execution on (customer_id, idempotency_key)
    PERFORM pg_advisory_xact_lock(hashtextextended('sarvex_order_idempotency:' || v_customer_id::text || ':' || v_clean_key, 0));

    -- Check existing idempotency record within 24-hour retention window
    SELECT response_payload, request_hash 
    INTO v_cached_response, v_cached_hash
    FROM public.order_idempotency_keys
    WHERE customer_id = v_customer_id 
      AND idempotency_key = v_clean_key
      AND created_at >= (NOW() - INTERVAL '24 hours');

    IF v_cached_response IS NOT NULL THEN
      -- If key was reused with a DIFFERENT payload, reject with 42804 error
      IF v_cached_hash IS NOT NULL AND v_cached_hash <> '' AND v_cached_hash <> v_payload_hash THEN
        RAISE EXCEPTION 'Idempotency key violation: The provided idempotency key was previously used with a different order request payload.'
          USING ERRCODE = '42804';
      END IF;
      -- Return cached response for identical idempotent replay
      RETURN v_cached_response;
    END IF;
  END IF;

  -- 1b. Per-customer transactional advisory lock & velocity check (abuse & fraud prevention)
  -- Applies to all orders (both 8-argument legacy and 9-argument calls)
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

  -- 2. Input validation: Required non-empty fields, phone (10 digits), PIN (6 digits starting 1-9)
  IF p_customer_name IS NULL OR LENGTH(TRIM(p_customer_name)) = 0 OR LENGTH(TRIM(p_customer_name)) > 100 THEN
    RAISE EXCEPTION 'Customer name is required and must not exceed 100 characters.';
  END IF;
  IF p_customer_phone IS NULL OR TRIM(p_customer_phone) !~ '^[0-9]{10}$' THEN
    RAISE EXCEPTION 'Valid 10-digit customer phone number is required.';
  END IF;
  IF p_shipping_address IS NULL OR LENGTH(TRIM(p_shipping_address)) < 5 OR LENGTH(TRIM(p_shipping_address)) > 300 THEN
    RAISE EXCEPTION 'Detailed delivery address must be between 5 and 300 characters.';
  END IF;
  IF p_city IS NULL OR LENGTH(TRIM(p_city)) = 0 OR LENGTH(TRIM(p_city)) > 100 THEN
    RAISE EXCEPTION 'City is required and must not exceed 100 characters.';
  END IF;
  IF p_state IS NULL OR LENGTH(TRIM(p_state)) = 0 OR LENGTH(TRIM(p_state)) > 100 THEN
    RAISE EXCEPTION 'State is required and must not exceed 100 characters.';
  END IF;
  IF p_pincode IS NULL OR TRIM(p_pincode) !~ '^[1-9][0-9]{5}$' THEN
    RAISE EXCEPTION 'Valid 6-digit Indian PIN code is required (first digit must be 1-9).';
  END IF;

  -- Validate optional customer email format
  IF p_customer_email IS NOT NULL AND TRIM(p_customer_email) != '' THEN
    IF LENGTH(TRIM(p_customer_email)) > 150 OR 
       TRIM(p_customer_email) !~* '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$' THEN
      RAISE EXCEPTION 'Invalid customer email address format.';
    END IF;
  END IF;

  -- Validate items JSON payload with sensible bounds (1 to 50 items)
  IF p_items IS NULL OR jsonb_typeof(p_items) != 'array' OR jsonb_array_length(p_items) = 0 OR jsonb_array_length(p_items) > 50 THEN
    RAISE EXCEPTION 'Cart must contain between 1 and 50 entries. Cannot place order.';
  END IF;

  -- Validate individual item elements for valid UUID syntax and bounded quantity (prevents integer overflow)
  FOR v_elem IN SELECT * FROM jsonb_array_elements(p_items)
  LOOP
    IF jsonb_typeof(v_elem) != 'object' THEN
      RAISE EXCEPTION 'Each cart item must be a JSON object.';
    END IF;
    IF (v_elem->>'product_id') IS NULL OR 
       (v_elem->>'product_id') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
      RAISE EXCEPTION 'Invalid or missing product_id UUID in cart items.';
    END IF;
    -- Strictly bounded regex prevents integer overflow before type casting
    IF (v_elem->>'quantity') IS NULL OR 
       (v_elem->>'quantity') !~ '^[1-9][0-9]{0,2}$' OR 
       (v_elem->>'quantity')::integer > 50 THEN
      RAISE EXCEPTION 'Invalid quantity in cart items: must be a positive integer between 1 and 50.';
    END IF;
  END LOOP;

  -- 3. Collision-resistant unique Order Code will be generated and validated in atomic retry loop in step 5.

  -- 4. Aggregate duplicate cart entries, lock rows deterministically, validate seller approval & stock
  FOR v_group IN
    SELECT 
      (item->>'product_id')::UUID AS prod_id,
      SUM((item->>'quantity')::INTEGER) AS total_qty
    FROM jsonb_array_elements(p_items) AS item
    GROUP BY (item->>'product_id')::UUID
    ORDER BY (item->>'product_id')::UUID -- Prevents deadlocks under high concurrency
  LOOP
    IF v_group.total_qty <= 0 OR v_group.total_qty > 50 THEN
      RAISE EXCEPTION 'Invalid quantity: Total items per product must be between 1 and 50.';
    END IF;

    -- Row-level lock on product row joining seller_shops
    SELECT 
      p.id, 
      p.product_name, 
      p.price_inr, 
      p.stock_quantity, 
      p.seller_shop_id, 
      p.image_url,
      s.shop_name,
      s.approval_status AS seller_status,
      COALESCE(s.commission_rate, 10.0) AS commission_rate
    INTO v_prod
    FROM public.products p
    JOIN public.seller_shops s ON s.id = p.seller_shop_id
    WHERE p.id = v_group.prod_id
    FOR UPDATE OF p FOR SHARE OF s;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Product with ID % does not exist or seller store was not found.', v_group.prod_id;
    END IF;

    -- Verify Seller Store is Approved (NULL-safe comparison)
    IF v_prod.seller_status IS DISTINCT FROM 'approved' THEN
      RAISE EXCEPTION 'Product "%" cannot be purchased because seller store "%" is not approved or active.', 
        v_prod.product_name, v_prod.shop_name;
    END IF;

    -- Verify Stock: NULL stock is strictly invalid; requested quantity must be available
    IF v_prod.stock_quantity IS NULL OR v_prod.stock_quantity < v_group.total_qty THEN
      RAISE EXCEPTION 'Insufficient stock for "%". Available: %, Requested: %', 
        v_prod.product_name, COALESCE(v_prod.stock_quantity::text, 'NULL'), v_group.total_qty;
    END IF;

    -- Authoritative final selling price strictly from products.price_inr (Loop 1)
    IF v_prod.price_inr IS NULL OR v_prod.price_inr <= 0 THEN
      RAISE EXCEPTION 'Invalid price configuration for product "%": price must be a positive number.', v_prod.product_name;
    END IF;

    v_unit_price := ROUND(v_prod.price_inr, 2);
    v_item_subtotal := ROUND(v_unit_price * v_group.total_qty, 2);
    v_calculated_total := v_calculated_total + v_item_subtotal;
  END LOOP;

  -- Ensure calculated order total is strictly positive
  IF v_calculated_total <= 0 THEN
    RAISE EXCEPTION 'Calculated order total must be a positive amount.';
  END IF;

  -- 5. Insert verified Order with Automatic Collision Retry Loop (SRX-YYMMDD-XXXXXXXXXX)
  v_attempts := 0;
  LOOP
    v_attempts := v_attempts + 1;
    v_order_code := 'SRX-' || TO_CHAR(NOW(), 'YYMMDD') || '-' || UPPER(SUBSTRING(REPLACE(gen_random_uuid()::text, '-', '') FROM 1 FOR 10));

    BEGIN
      INSERT INTO public.orders (
        id,
        order_code,
        customer_id,
        customer_name,
        customer_phone,
        customer_email,
        shipping_address,
        city,
        state,
        pincode,
        total_amount,
        payment_method,
        status
      ) VALUES (
        v_order_id,
        v_order_code,
        v_customer_id,
        TRIM(p_customer_name),
        TRIM(p_customer_phone),
        NULLIF(TRIM(p_customer_email), ''),
        TRIM(p_shipping_address),
        TRIM(p_city),
        TRIM(p_state),
        TRIM(p_pincode),
        v_calculated_total,
        'cod',
        'placed'
      );

      EXIT; -- Insert succeeded, exit retry loop
    EXCEPTION
      WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint_name = CONSTRAINT_NAME;
        IF v_constraint_name IN ('orders_order_code_key', 'orders_code_key') THEN
          IF v_attempts >= 5 THEN
            RAISE EXCEPTION 'Failed to generate a unique order code after % attempts. Please try again.', v_attempts;
          END IF;
        ELSE
          RAISE; -- Re-raise other unique constraint violations immediately
        END IF;
    END;
  END LOOP;

  -- 6. Insert Order Items & Deduct Stock Atomically
  FOR v_group IN
    SELECT 
      (item->>'product_id')::UUID AS prod_id,
      SUM((item->>'quantity')::INTEGER) AS total_qty
    FROM jsonb_array_elements(p_items) AS item
    GROUP BY (item->>'product_id')::UUID
    ORDER BY (item->>'product_id')::UUID
  LOOP
    SELECT 
      p.id, 
      p.product_name, 
      p.price_inr, 
      p.seller_shop_id, 
      p.image_url,
      COALESCE(s.commission_rate, 10.0) AS commission_rate
    INTO v_prod
    FROM public.products p
    LEFT JOIN public.seller_shops s ON s.id = p.seller_shop_id
    WHERE p.id = v_group.prod_id;

    -- Authoritative final selling price strictly from products.price_inr (Loop 2 - identical to Loop 1)
    IF v_prod.price_inr IS NULL OR v_prod.price_inr <= 0 THEN
      RAISE EXCEPTION 'Invalid price configuration for product "%": price must be a positive number.', v_prod.product_name;
    END IF;

    v_unit_price := ROUND(v_prod.price_inr, 2);
    v_item_subtotal := ROUND(v_unit_price * v_group.total_qty, 2);
    v_commission_rate := COALESCE(v_prod.commission_rate, 10.0);
    v_commission_amount := ROUND((v_item_subtotal * v_commission_rate / 100.0), 2);
    v_seller_payable := v_item_subtotal - v_commission_amount;

    v_order_item_id := gen_random_uuid();

    INSERT INTO public.order_items (
      id,
      order_id,
      product_id,
      seller_shop_id,
      product_name,
      price_inr,
      quantity,
      commission_rate,
      commission_amount,
      seller_payable_amount,
      image_url,
      item_status
    ) VALUES (
      v_order_item_id,
      v_order_id,
      v_prod.id,
      v_prod.seller_shop_id,
      v_prod.product_name,
      v_unit_price,
      v_group.total_qty,
      v_commission_rate,
      v_commission_amount,
      v_seller_payable,
      v_prod.image_url,
      'placed'
    );

    INSERT INTO sarvex_internal.order_rpc_context (
      txid, backend_pid, operation, order_id, order_item_id, product_id, expected_stock_delta
    ) VALUES (
      txid_current(), pg_backend_pid(), 'place_order', v_order_id, v_order_item_id, v_prod.id, -v_group.total_qty
    );

    UPDATE public.products
    SET stock_quantity = stock_quantity - v_group.total_qty, updated_at = NOW()
    WHERE id = v_prod.id
      AND stock_quantity >= v_group.total_qty;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Insufficient stock during atomic checkout deduction for "%".', v_prod.product_name
        USING ERRCODE = 'P0001';
    END IF;

    DELETE FROM sarvex_internal.order_rpc_context
    WHERE txid = txid_current()
      AND backend_pid = pg_backend_pid()
      AND operation = 'place_order'
      AND order_id = v_order_id
      AND order_item_id = v_order_item_id;
  END LOOP;

  -- 7. Clear customer cart
  DELETE FROM public.cart_items WHERE owner_id = v_customer_id;

  v_result := jsonb_build_object(
    'success', true,
    'order_id', v_order_id,
    'order_code', v_order_code,
    'total_amount', v_calculated_total,
    'status', 'placed'
  );

  -- 8. Store idempotency record if client provided an explicit idempotency key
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
END;
$$;

ALTER FUNCTION public.place_sarvex_order(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, JSONB, TEXT) OWNER TO postgres;

-- 8-argument backward-compatible overload forwarding to 9-argument procedure
CREATE OR REPLACE FUNCTION public.place_sarvex_order(
  p_customer_name TEXT,
  p_customer_phone TEXT,
  p_customer_email TEXT,
  p_shipping_address TEXT,
  p_city TEXT,
  p_state TEXT,
  p_pincode TEXT,
  p_items JSONB
)
RETURNS JSONB
LANGUAGE sql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
  SELECT public.place_sarvex_order(
    p_customer_name,
    p_customer_phone,
    p_customer_email,
    p_shipping_address,
    p_city,
    p_state,
    p_pincode,
    p_items,
    NULL
  );
$$;

ALTER FUNCTION public.place_sarvex_order(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, JSONB) OWNER TO postgres;

-- 12b. HARDENED CUSTOMER / ADMIN ORDER CANCELLATION RPC WITH ATOMIC STOCK RESTORATION
CREATE OR REPLACE FUNCTION public.cancel_sarvex_order(p_order_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
DECLARE
  v_caller_uid UUID;
  v_order RECORD;
  v_item RECORD;
  v_blocked_count INTEGER := 0;
BEGIN
  v_caller_uid := auth.uid();
  IF v_caller_uid IS NULL AND NOT public.is_sarvex_admin() THEN
    RAISE EXCEPTION 'Authentication required to cancel an order.' USING ERRCODE = '42501';
  END IF;

  IF p_order_id IS NULL THEN
    RAISE EXCEPTION 'Order ID is required.' USING ERRCODE = '22023';
  END IF;

  -- 1. Unlocked pre-check: reject unknown orders or unauthorized callers before acquiring row locks
  SELECT id, customer_id
  INTO v_order
  FROM public.orders
  WHERE id = p_order_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found.' USING ERRCODE = 'P0002';
  END IF;

  IF v_order.customer_id IS DISTINCT FROM v_caller_uid AND NOT public.is_sarvex_admin() THEN
    RAISE EXCEPTION 'Unauthorized: You do not own this order.' USING ERRCODE = '42501';
  END IF;

  -- 2. Canonical Lock Order Step 1: Lock ALL order_items of this order deterministically before public.orders
  -- Matches seller status update lock order (order_items -> trg_sync_parent_order_status -> orders) to prevent 40P01 deadlocks
  PERFORM 1
  FROM public.order_items
  WHERE order_id = p_order_id
  ORDER BY id
  FOR UPDATE;

  -- 3. Canonical Lock Order Step 2: Lock parent order and re-verify ownership & status post-lock (zero TOCTOU)
  SELECT id, order_code, customer_id, status
  INTO v_order
  FROM public.orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found.' USING ERRCODE = 'P0002';
  END IF;

  IF v_order.customer_id IS DISTINCT FROM v_caller_uid AND NOT public.is_sarvex_admin() THEN
    RAISE EXCEPTION 'Unauthorized: You do not own this order.' USING ERRCODE = '42501';
  END IF;

  IF v_order.status = 'cancelled' THEN
    RETURN jsonb_build_object('success', true, 'order_id', v_order.id, 'order_code', v_order.order_code, 'status', 'cancelled');
  END IF;

  IF NOT public.is_sarvex_admin() AND v_order.status NOT IN ('placed', 'confirmed') THEN
    RAISE EXCEPTION 'Order cannot be cancelled after packing or dispatch (current status: %).', v_order.status
      USING ERRCODE = '22023';
  END IF;

  IF NOT public.is_sarvex_admin() THEN
    SELECT COUNT(*) INTO v_blocked_count
    FROM public.order_items
    WHERE order_id = v_order.id
      AND item_status IN ('packed', 'shipped', 'out_for_delivery', 'delivered');

    IF v_blocked_count > 0 THEN
      RAISE EXCEPTION 'One or more items in this order have already been packed or dispatched and cannot be cancelled by the customer.'
        USING ERRCODE = '22023';
    END IF;
  END IF;

  -- 4. Canonical Lock Order Step 3: Lock products in deterministic product_id order, restore stock, and cancel items
  FOR v_item IN
    SELECT id, product_id, quantity, item_status
    FROM public.order_items
    WHERE order_id = v_order.id
      AND item_status <> 'cancelled'
    ORDER BY product_id NULLS LAST, id
  LOOP
    IF NOT public.is_sarvex_admin() AND v_item.item_status NOT IN ('placed', 'confirmed') THEN
      RAISE EXCEPTION 'One or more items in this order have already been packed or dispatched and cannot be cancelled by the customer.'
        USING ERRCODE = '22023';
    END IF;

    IF v_item.product_id IS NOT NULL THEN
      PERFORM 1 FROM public.products WHERE id = v_item.product_id FOR UPDATE;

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
      WHERE txid = txid_current()
        AND backend_pid = pg_backend_pid()
        AND operation = 'cancel_order_stock'
        AND order_id = v_order.id
        AND order_item_id = v_item.id;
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
    WHERE txid = txid_current()
      AND backend_pid = pg_backend_pid()
      AND operation = 'cancel_order_item'
      AND order_id = v_order.id
      AND order_item_id = v_item.id;
  END LOOP;

  UPDATE public.orders
  SET status = 'cancelled', updated_at = NOW()
  WHERE id = v_order.id;

  RETURN jsonb_build_object(
    'success', true,
    'order_id', v_order.id,
    'order_code', v_order.order_code,
    'status', 'cancelled'
  );
END;
$$;

ALTER FUNCTION public.cancel_sarvex_order(UUID) OWNER TO postgres;

-- ============================================================================
-- 13. SECURE HELPFUL VOTE RPC WITH DUPLICATE PROTECTION
-- ============================================================================
CREATE OR REPLACE FUNCTION public.vote_review_helpful(p_review_id UUID)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
DECLARE
  v_uid UUID;
  v_author_id UUID;
  v_vote_id UUID;
  new_count INTEGER;
BEGIN
  v_uid := auth.uid();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required to vote on reviews.';
  END IF;

  IF p_review_id IS NULL THEN
    RAISE EXCEPTION 'Review ID is required.';
  END IF;

  -- Verify target review exists, lock row, and prevent author self-voting
  SELECT customer_id INTO v_author_id
  FROM public.reviews 
  WHERE id = p_review_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Review not found.';
  END IF;

  IF v_author_id = v_uid THEN
    RAISE EXCEPTION 'Authors cannot vote their own reviews as helpful.';
  END IF;

  -- Atomic INSERT with duplicate prevention (ON CONFLICT DO NOTHING)
  INSERT INTO public.review_helpful_votes (id, review_id, user_id, created_at)
  VALUES (gen_random_uuid(), p_review_id, v_uid, NOW())
  ON CONFLICT (review_id, user_id) DO NOTHING
  RETURNING id INTO v_vote_id;

  IF v_vote_id IS NULL THEN
    RAISE EXCEPTION 'You have already voted this review as helpful.';
  END IF;

  -- Atomic synchronization of helpful_count is managed by the trg_sync_review_helpful_count
  -- trigger on public.review_helpful_votes, executing at trigger depth > 1 without custom GUCs.
  -- Fetch the authoritative count directly from public.reviews.
  SELECT helpful_count INTO new_count
  FROM public.reviews
  WHERE id = p_review_id;

  RETURN COALESCE(new_count, 0);
END;
$$;

ALTER FUNCTION public.vote_review_helpful(UUID) OWNER TO postgres;

-- ============================================================================
-- 14. EXPLICIT FUNCTION GRANTS, DEFAULT PRIVILEGES & REVOCATIONS
-- ============================================================================
-- Harden defaults as well as existing objects. Supabase's project-level defaults can
-- otherwise re-grant broad rights to every future public table/function/sequence.
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  REVOKE ALL ON TABLES FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  REVOKE ALL ON SEQUENCES FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.is_sarvex_admin() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_sarvex_admin() TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_sarvex_admin() TO service_role;
-- Anon grant is strictly required so that public SELECT policies (e.g., on products and banners)
-- can evaluate is_sarvex_admin(). The function returns FALSE for anon callers, preventing any escalation.
GRANT EXECUTE ON FUNCTION public.is_sarvex_admin() TO anon;

REVOKE ALL ON FUNCTION public.claim_sarvex_admin_seat() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.claim_sarvex_admin_seat() TO authenticated;
GRANT EXECUTE ON FUNCTION public.claim_sarvex_admin_seat() TO service_role;

REVOKE ALL ON FUNCTION public.bootstrap_first_admin(TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bootstrap_first_admin(TEXT) TO service_role;

REVOKE ALL ON FUNCTION public.bootstrap_first_admin_for_user(UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bootstrap_first_admin_for_user(UUID) TO service_role;

REVOKE ALL ON FUNCTION public.is_seller_shop_owner(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_seller_shop_owner(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_seller_shop_owner(UUID) TO service_role;
-- Anon grant is required so public SELECT policy on products can evaluate is_seller_shop_owner
GRANT EXECUTE ON FUNCTION public.is_seller_shop_owner(UUID) TO anon;

REVOKE ALL ON FUNCTION public.is_approved_seller_shop(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_approved_seller_shop(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_approved_seller_shop(UUID) TO service_role;
-- Anon grant is required so public SELECT policy on products can evaluate is_approved_seller_shop
GRANT EXECUTE ON FUNCTION public.is_approved_seller_shop(UUID) TO anon;

REVOKE ALL ON FUNCTION public.get_approved_seller_profiles() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_approved_seller_profiles() TO anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_seller_order_delivery_header(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_seller_order_delivery_header(UUID) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.has_verified_purchase(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.has_verified_purchase(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.has_verified_purchase(UUID, UUID) TO service_role;

REVOKE ALL ON FUNCTION public.order_has_seller_item(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.order_has_seller_item(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.order_has_seller_item(UUID) TO service_role;

REVOKE ALL ON FUNCTION public.is_order_customer(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_order_customer(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_order_customer(UUID) TO service_role;

-- place_sarvex_order: Strictly authenticated and service_role (NO anon execution)
REVOKE ALL ON FUNCTION public.place_sarvex_order(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.place_sarvex_order(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION public.place_sarvex_order(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, JSONB) TO service_role;

REVOKE ALL ON FUNCTION public.place_sarvex_order(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, JSONB, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.place_sarvex_order(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.place_sarvex_order(TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, JSONB, TEXT) TO service_role;

REVOKE ALL ON FUNCTION public.vote_review_helpful(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.vote_review_helpful(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.vote_review_helpful(UUID) TO service_role;

REVOKE ALL ON FUNCTION public.cancel_sarvex_order(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_sarvex_order(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_sarvex_order(UUID) TO service_role;

REVOKE ALL ON FUNCTION public.is_payout_shop_owner(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_payout_shop_owner(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_payout_shop_owner(UUID) TO service_role;

-- Trigger-only SECURITY DEFINER functions must never be callable as browser RPCs.
REVOKE ALL ON FUNCTION public.handle_new_sarvex_user() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.handle_new_sarvex_user() TO service_role;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'supabase_auth_admin') THEN
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.handle_new_sarvex_user() TO supabase_auth_admin';
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.protect_customer_account_role() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.protect_seller_shop_status() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.protect_order_item_fields() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.protect_product_fields() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.protect_and_verify_review() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.sync_product_review_stats() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.sync_review_helpful_count() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.sync_parent_order_status() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.protect_customer_address() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.protect_seller_payouts() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.prevent_audit_log_mutation() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.log_admin_governance_action() FROM PUBLIC, anon, authenticated;

-- Table & View Privileges: Strict least-privilege isolation
-- seller_shops privilege isolation (Table-level revocation strips all privileges on table and all columns)
REVOKE ALL ON TABLE public.seller_shops FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON TABLE public.seller_shops TO authenticated;
GRANT ALL ON TABLE public.seller_shops TO service_role;

-- customer_profiles privilege isolation
REVOKE ALL ON TABLE public.customer_profiles FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON TABLE public.customer_profiles TO authenticated;
GRANT ALL ON TABLE public.customer_profiles TO service_role;

-- products privilege isolation
REVOKE ALL ON TABLE public.products FROM PUBLIC;
GRANT SELECT ON TABLE public.products TO anon, authenticated, service_role;
GRANT INSERT, UPDATE, DELETE ON TABLE public.products TO authenticated;
GRANT ALL ON TABLE public.products TO service_role;

-- cart_items privilege isolation
REVOKE ALL ON TABLE public.cart_items FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.cart_items TO authenticated;
GRANT ALL ON TABLE public.cart_items TO service_role;

-- orders privilege isolation
REVOKE ALL ON TABLE public.orders FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.orders TO authenticated;
GRANT ALL ON TABLE public.orders TO service_role;

-- order_items privilege isolation
REVOKE ALL ON TABLE public.order_items FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.order_items TO authenticated;
GRANT UPDATE (item_status) ON TABLE public.order_items TO authenticated;
GRANT ALL ON TABLE public.order_items TO service_role;

-- order_idempotency_keys privilege isolation (SELECT only; writes strictly via place_sarvex_order RPC)
REVOKE ALL ON TABLE public.order_idempotency_keys FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.order_idempotency_keys TO authenticated;
GRANT ALL ON TABLE public.order_idempotency_keys TO service_role;

-- reviews privilege isolation
REVOKE ALL ON TABLE public.reviews FROM PUBLIC;
GRANT SELECT ON TABLE public.reviews TO anon, authenticated, service_role;
GRANT INSERT, UPDATE, DELETE ON TABLE public.reviews TO authenticated;
GRANT ALL ON TABLE public.reviews TO service_role;

-- review_helpful_votes privilege isolation (Protects voter user IDs from anonymous harvesting; client writes strictly via vote_review_helpful RPC)
REVOKE ALL ON TABLE public.review_helpful_votes FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.review_helpful_votes TO authenticated;
GRANT ALL ON TABLE public.review_helpful_votes TO service_role;

-- wishlist_items privilege isolation
REVOKE ALL ON TABLE public.wishlist_items FROM PUBLIC, anon;
GRANT SELECT, INSERT, DELETE ON TABLE public.wishlist_items TO authenticated;
GRANT ALL ON TABLE public.wishlist_items TO service_role;

-- sarvex_admin_allowlist privilege isolation
REVOKE ALL ON TABLE public.sarvex_admin_allowlist FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.sarvex_admin_allowlist TO authenticated;
GRANT ALL ON TABLE public.sarvex_admin_allowlist TO service_role;

-- categories privilege isolation (Admin RLS enforces write isolation)
REVOKE ALL ON TABLE public.categories FROM PUBLIC;
GRANT SELECT ON TABLE public.categories TO anon, authenticated, service_role;
GRANT INSERT, UPDATE, DELETE ON TABLE public.categories TO authenticated;
GRANT ALL ON TABLE public.categories TO service_role;

-- customer_addresses privilege isolation
REVOKE ALL ON TABLE public.customer_addresses FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.customer_addresses TO authenticated;
GRANT ALL ON TABLE public.customer_addresses TO service_role;

-- banners privilege isolation
REVOKE ALL ON TABLE public.banners FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.banners TO anon, authenticated, service_role;
GRANT INSERT, UPDATE, DELETE ON TABLE public.banners TO authenticated;
GRANT ALL ON TABLE public.banners TO service_role;

-- seller_payouts privilege isolation
REVOKE ALL ON TABLE public.seller_payouts FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.seller_payouts TO authenticated;
GRANT ALL ON TABLE public.seller_payouts TO service_role;

-- admin_audit_logs privilege isolation (append-only via SECURITY DEFINER triggers)
REVOKE ALL ON TABLE public.admin_audit_logs FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.admin_audit_logs TO authenticated;
GRANT ALL ON TABLE public.admin_audit_logs TO service_role;

-- profiles view: Authenticated users view their own profile; anonymous access blocked
REVOKE ALL ON TABLE public.profiles FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.profiles TO authenticated, service_role;

-- sellers view: Public discovery for approved shops only
REVOKE ALL ON TABLE public.sellers FROM PUBLIC;
GRANT SELECT ON TABLE public.sellers TO anon, authenticated, service_role;

-- seller_order_items_view: Authenticated sellers and platform admins only (NO anon access)
REVOKE ALL ON TABLE public.seller_order_items_view FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.seller_order_items_view TO authenticated, service_role;

-- ============================================================================
-- 15. ROW LEVEL SECURITY (RLS) POLICIES — IDEMPOTENT & RECURSION-FREE
-- ============================================================================

ALTER TABLE public.customer_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_profiles FORCE ROW LEVEL SECURITY;
ALTER TABLE public.seller_shops ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.seller_shops FORCE ROW LEVEL SECURITY;
ALTER TABLE public.products ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cart_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cart_items FORCE ROW LEVEL SECURITY;
ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.orders FORCE ROW LEVEL SECURITY;
ALTER TABLE public.order_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.order_items FORCE ROW LEVEL SECURITY;
ALTER TABLE public.order_idempotency_keys ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.order_idempotency_keys FORCE ROW LEVEL SECURITY;
ALTER TABLE public.reviews ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.review_helpful_votes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.review_helpful_votes FORCE ROW LEVEL SECURITY;
ALTER TABLE public.wishlist_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wishlist_items FORCE ROW LEVEL SECURITY;
ALTER TABLE public.categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sarvex_admin_allowlist ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sarvex_admin_allowlist FORCE ROW LEVEL SECURITY;
ALTER TABLE public.customer_addresses ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.customer_addresses FORCE ROW LEVEL SECURITY;
ALTER TABLE public.banners ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.seller_payouts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.seller_payouts FORCE ROW LEVEL SECURITY;
ALTER TABLE public.admin_audit_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.admin_audit_logs FORCE ROW LEVEL SECURITY;

-- ----------------------------------------------------------------------------
-- customer_profiles: Private access only (No public SELECT)
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Users view own profile or admin" ON public.customer_profiles;
CREATE POLICY "Users view own profile or admin"
  ON public.customer_profiles FOR SELECT
  USING (auth.uid() = owner_id OR public.is_sarvex_admin());

DROP POLICY IF EXISTS "Users can create their own profile" ON public.customer_profiles;
CREATE POLICY "Users can create their own profile"
  ON public.customer_profiles FOR INSERT
  WITH CHECK (
    auth.uid() = owner_id 
    AND (account_role IS NULL OR account_role = 'customer' OR public.is_sarvex_admin())
  );

DROP POLICY IF EXISTS "Users can update their own profile details" ON public.customer_profiles;
CREATE POLICY "Users can update their own profile details"
  ON public.customer_profiles FOR UPDATE
  USING (auth.uid() = owner_id OR public.is_sarvex_admin())
  WITH CHECK (auth.uid() = owner_id OR public.is_sarvex_admin());

-- ----------------------------------------------------------------------------
-- seller_shops: Private access only (Owner & Admin only). Public discovery via public.sellers view.
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Public can view approved seller shops" ON public.seller_shops;
DROP POLICY IF EXISTS "Sellers and Admins view seller shops" ON public.seller_shops;
CREATE POLICY "Sellers and Admins view seller shops"
  ON public.seller_shops FOR SELECT
  USING ((auth.uid() IS NOT NULL AND owner_id = auth.uid()) OR public.is_sarvex_admin());

DROP POLICY IF EXISTS "Authenticated users can register a shop" ON public.seller_shops;
CREATE POLICY "Authenticated users can register a shop"
  ON public.seller_shops FOR INSERT
  WITH CHECK (
    approval_status = 'pending' 
    AND auth.uid() = owner_id
  );

DROP POLICY IF EXISTS "Sellers can update their own shop details" ON public.seller_shops;
CREATE POLICY "Sellers can update their own shop details"
  ON public.seller_shops FOR UPDATE
  USING (owner_id = auth.uid() OR public.is_sarvex_admin())
  WITH CHECK (owner_id = auth.uid() OR public.is_sarvex_admin());

-- ----------------------------------------------------------------------------
-- products
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Public can view products from approved shops" ON public.products;
CREATE POLICY "Public can view products from approved shops"
  ON public.products FOR SELECT
  USING (
    public.is_approved_seller_shop(seller_shop_id)
    OR public.is_seller_shop_owner(seller_shop_id)
    OR public.is_sarvex_admin()
  );

DROP POLICY IF EXISTS "Sellers can add products to their own shop" ON public.products;
CREATE POLICY "Sellers can add products to their own shop"
  ON public.products FOR INSERT
  WITH CHECK (
    public.is_seller_shop_owner(seller_shop_id) OR public.is_sarvex_admin()
  );

DROP POLICY IF EXISTS "Sellers can update products in their own shop" ON public.products;
CREATE POLICY "Sellers can update products in their own shop"
  ON public.products FOR UPDATE
  USING (
    public.is_seller_shop_owner(seller_shop_id) OR public.is_sarvex_admin()
  )
  WITH CHECK (
    public.is_seller_shop_owner(seller_shop_id) OR public.is_sarvex_admin()
  );

DROP POLICY IF EXISTS "Sellers can delete products from their own shop" ON public.products;
CREATE POLICY "Sellers can delete products from their own shop"
  ON public.products FOR DELETE
  USING (
    public.is_seller_shop_owner(seller_shop_id) OR public.is_sarvex_admin()
  );

-- ----------------------------------------------------------------------------
-- cart_items (Owner Privacy)
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Users can view only their own cart items" ON public.cart_items;
CREATE POLICY "Users can view only their own cart items"
  ON public.cart_items FOR SELECT
  USING (auth.uid() = owner_id);

DROP POLICY IF EXISTS "Users can insert into their own cart" ON public.cart_items;
CREATE POLICY "Users can insert into their own cart"
  ON public.cart_items FOR INSERT
  WITH CHECK (auth.uid() = owner_id);

DROP POLICY IF EXISTS "Users can update their own cart items" ON public.cart_items;
CREATE POLICY "Users can update their own cart items"
  ON public.cart_items FOR UPDATE
  USING (auth.uid() = owner_id)
  WITH CHECK (auth.uid() = owner_id);

DROP POLICY IF EXISTS "Users can delete their own cart items" ON public.cart_items;
CREATE POLICY "Users can delete their own cart items"
  ON public.cart_items FOR DELETE
  USING (auth.uid() = owner_id);

-- ----------------------------------------------------------------------------
-- orders: Direct INSERT and direct UPDATE are intentionally blocked at the privilege layer (authenticated holds SELECT only).
-- Orders are created strictly via place_sarvex_order RPC; status changes flow through order_items rollup (trg_sync_parent_order_status) or cancel_sarvex_order(UUID).
-- Multi-vendor isolation: Customers and Admins only on base table. Sellers use seller_order_items_view.
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Customers and Sellers view relevant orders" ON public.orders;
DROP POLICY IF EXISTS "Customers and Admins view relevant orders" ON public.orders;
CREATE POLICY "Customers and Admins view relevant orders"
  ON public.orders FOR SELECT
  USING (
    (auth.uid() IS NOT NULL AND customer_id = auth.uid())
    OR public.is_sarvex_admin()
  );

DROP POLICY IF EXISTS "Customers insert their own orders" ON public.orders;
DROP POLICY IF EXISTS "Only admins or trusted procedures create orders" ON public.orders;
CREATE POLICY "Only admins or trusted procedures create orders"
  ON public.orders FOR INSERT
  WITH CHECK (public.is_sarvex_admin());

-- Retained as fail-closed RLS completeness guard (service_role/Harbor parity); direct authenticated UPDATE remains revoked above.
DROP POLICY IF EXISTS "Only Admins can update global order status" ON public.orders;
CREATE POLICY "Only Admins can update global order status"
  ON public.orders FOR UPDATE
  USING (public.is_sarvex_admin())
  WITH CHECK (public.is_sarvex_admin());

-- ----------------------------------------------------------------------------
-- order_idempotency_keys: Private to customer or admin
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Users view own idempotency keys" ON public.order_idempotency_keys;
CREATE POLICY "Users view own idempotency keys"
  ON public.order_idempotency_keys FOR SELECT
  USING (auth.uid() = customer_id OR public.is_sarvex_admin());

-- ----------------------------------------------------------------------------
-- order_items: Direct INSERT blocked for regular users; created only via place_sarvex_order RPC
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "View order items" ON public.order_items;
CREATE POLICY "View order items"
  ON public.order_items FOR SELECT
  USING (
    (auth.uid() IS NOT NULL AND public.is_order_customer(order_id))
    OR public.is_seller_shop_owner(seller_shop_id)
    OR public.is_sarvex_admin()
  );

DROP POLICY IF EXISTS "Customers insert order items for their own orders" ON public.order_items;
DROP POLICY IF EXISTS "Only admins or trusted procedures insert order items" ON public.order_items;
CREATE POLICY "Only admins or trusted procedures insert order items"
  ON public.order_items FOR INSERT
  WITH CHECK (public.is_sarvex_admin());

DROP POLICY IF EXISTS "Sellers can update only their own order items status" ON public.order_items;
CREATE POLICY "Sellers can update only their own order items status"
  ON public.order_items FOR UPDATE
  USING (
    public.is_seller_shop_owner(seller_shop_id) OR public.is_sarvex_admin()
  )
  WITH CHECK (
    public.is_seller_shop_owner(seller_shop_id) OR public.is_sarvex_admin()
  );

-- ----------------------------------------------------------------------------
-- reviews
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Public can view all reviews" ON public.reviews;
CREATE POLICY "Public can view all reviews"
  ON public.reviews FOR SELECT
  USING (true);

DROP POLICY IF EXISTS "Verified buyers can submit reviews" ON public.reviews;
CREATE POLICY "Verified buyers can submit reviews"
  ON public.reviews FOR INSERT
  WITH CHECK (
    auth.uid() IS NOT NULL
    AND customer_id = auth.uid()
  );

DROP POLICY IF EXISTS "Customers can update their own reviews" ON public.reviews;
CREATE POLICY "Customers can update their own reviews"
  ON public.reviews FOR UPDATE
  USING (auth.uid() = customer_id OR public.is_sarvex_admin())
  WITH CHECK (auth.uid() = customer_id OR public.is_sarvex_admin());

DROP POLICY IF EXISTS "Customers can delete their own reviews" ON public.reviews;
CREATE POLICY "Customers can delete their own reviews"
  ON public.reviews FOR DELETE
  USING (auth.uid() = customer_id OR public.is_sarvex_admin());

-- ----------------------------------------------------------------------------
-- review_helpful_votes: Direct user INSERT blocked. Only vote_review_helpful() RPC or admins.
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Users can view review votes" ON public.review_helpful_votes;
DROP POLICY IF EXISTS "Users view own review votes" ON public.review_helpful_votes;
CREATE POLICY "Users view own review votes"
  ON public.review_helpful_votes FOR SELECT
  USING (auth.uid() = user_id OR public.is_sarvex_admin());

DROP POLICY IF EXISTS "Users can insert their own review vote" ON public.review_helpful_votes;
DROP POLICY IF EXISTS "Only admins or trusted procedures insert review votes" ON public.review_helpful_votes;
CREATE POLICY "Only admins or trusted procedures insert review votes"
  ON public.review_helpful_votes FOR INSERT
  WITH CHECK (public.is_sarvex_admin());

DROP POLICY IF EXISTS "Only admins manage review votes" ON public.review_helpful_votes;
CREATE POLICY "Only admins manage review votes"
  ON public.review_helpful_votes FOR UPDATE
  USING (public.is_sarvex_admin())
  WITH CHECK (public.is_sarvex_admin());

DROP POLICY IF EXISTS "Only admins delete review votes" ON public.review_helpful_votes;
CREATE POLICY "Only admins delete review votes"
  ON public.review_helpful_votes FOR DELETE
  USING (public.is_sarvex_admin());

-- ----------------------------------------------------------------------------
-- wishlist_items
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Users can manage their own wishlist" ON public.wishlist_items;
CREATE POLICY "Users can manage their own wishlist"
  ON public.wishlist_items FOR ALL
  USING (auth.uid() = owner_id)
  WITH CHECK (auth.uid() = owner_id);

-- ----------------------------------------------------------------------------
-- categories (Command-specific admin policies avoid duplicate permissive SELECT)
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Public read categories" ON public.categories;
CREATE POLICY "Public read categories"
  ON public.categories FOR SELECT
  USING (true);

DROP POLICY IF EXISTS "Admins manage categories" ON public.categories;
DROP POLICY IF EXISTS "Admins insert categories" ON public.categories;
CREATE POLICY "Admins insert categories"
  ON public.categories FOR INSERT
  WITH CHECK ((SELECT public.is_sarvex_admin()));

DROP POLICY IF EXISTS "Admins update categories" ON public.categories;
CREATE POLICY "Admins update categories"
  ON public.categories FOR UPDATE
  USING ((SELECT public.is_sarvex_admin()))
  WITH CHECK ((SELECT public.is_sarvex_admin()));

DROP POLICY IF EXISTS "Admins delete categories" ON public.categories;
CREATE POLICY "Admins delete categories"
  ON public.categories FOR DELETE
  USING ((SELECT public.is_sarvex_admin()));

-- ----------------------------------------------------------------------------
-- sarvex_admin_allowlist (Single ALL policy covers SELECT + writes without overlap)
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Only admins view admin allowlist" ON public.sarvex_admin_allowlist;
DROP POLICY IF EXISTS "Only admins manage admin allowlist" ON public.sarvex_admin_allowlist;
CREATE POLICY "Only admins manage admin allowlist"
  ON public.sarvex_admin_allowlist FOR ALL
  USING ((SELECT public.is_sarvex_admin()))
  WITH CHECK ((SELECT public.is_sarvex_admin()));

-- ----------------------------------------------------------------------------
-- customer_addresses
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Users manage their own addresses" ON public.customer_addresses;
CREATE POLICY "Users manage their own addresses"
  ON public.customer_addresses FOR ALL
  USING (auth.uid() = owner_id OR public.is_sarvex_admin())
  WITH CHECK (auth.uid() = owner_id OR public.is_sarvex_admin());

-- ----------------------------------------------------------------------------
-- banners (Command-specific admin policies avoid duplicate permissive SELECT)
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Public view active banners" ON public.banners;
CREATE POLICY "Public view active banners"
  ON public.banners FOR SELECT
  USING (is_active = true OR (SELECT public.is_sarvex_admin()));

DROP POLICY IF EXISTS "Admins manage banners" ON public.banners;
DROP POLICY IF EXISTS "Admins insert banners" ON public.banners;
CREATE POLICY "Admins insert banners"
  ON public.banners FOR INSERT
  WITH CHECK ((SELECT public.is_sarvex_admin()));

DROP POLICY IF EXISTS "Admins update banners" ON public.banners;
CREATE POLICY "Admins update banners"
  ON public.banners FOR UPDATE
  USING ((SELECT public.is_sarvex_admin()))
  WITH CHECK ((SELECT public.is_sarvex_admin()));

DROP POLICY IF EXISTS "Admins delete banners" ON public.banners;
CREATE POLICY "Admins delete banners"
  ON public.banners FOR DELETE
  USING ((SELECT public.is_sarvex_admin()));

-- ----------------------------------------------------------------------------
-- seller_payouts (Command-specific admin policies avoid duplicate permissive SELECT)
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Sellers and Admins view seller payouts" ON public.seller_payouts;
CREATE POLICY "Sellers and Admins view seller payouts"
  ON public.seller_payouts FOR SELECT
  USING (
    (auth.uid() IS NOT NULL AND public.is_payout_shop_owner(seller_shop_id))
    OR (SELECT public.is_sarvex_admin())
  );

DROP POLICY IF EXISTS "Admins manage seller payouts" ON public.seller_payouts;
DROP POLICY IF EXISTS "Admins insert seller payouts" ON public.seller_payouts;
CREATE POLICY "Admins insert seller payouts"
  ON public.seller_payouts FOR INSERT
  WITH CHECK ((SELECT public.is_sarvex_admin()));

DROP POLICY IF EXISTS "Admins update seller payouts" ON public.seller_payouts;
CREATE POLICY "Admins update seller payouts"
  ON public.seller_payouts FOR UPDATE
  USING ((SELECT public.is_sarvex_admin()))
  WITH CHECK ((SELECT public.is_sarvex_admin()));

DROP POLICY IF EXISTS "Admins delete seller payouts" ON public.seller_payouts;
CREATE POLICY "Admins delete seller payouts"
  ON public.seller_payouts FOR DELETE
  USING ((SELECT public.is_sarvex_admin()));

-- ----------------------------------------------------------------------------
-- admin_audit_logs (Read-only for admins; written strictly by triggers)
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Only admins view audit logs" ON public.admin_audit_logs;
CREATE POLICY "Only admins view audit logs"
  ON public.admin_audit_logs FOR SELECT
  USING (public.is_sarvex_admin());

-- ============================================================================
-- 16. STORAGE SECURITY POLICIES: product-images BUCKET
-- Restricts uploads, updates, deletes to approved sellers in their own auth.uid() folder
-- Enforces 5MB file size limit and valid image MIME types
-- ============================================================================
DO $$
DECLARE
  v_storage_schema_exists BOOLEAN := FALSE;
  v_storage_objects_exists BOOLEAN := FALSE;
  v_can_manage_storage BOOLEAN := FALSE;
  v_storage_owner TEXT;
BEGIN
  SELECT EXISTS (
    SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname = 'storage'
  ) INTO v_storage_schema_exists;

  IF NOT v_storage_schema_exists THEN
    RAISE WARNING 'SKIPPED_STORAGE_HARDENING: schema "storage" does not exist; storage buckets and storage.objects RLS policies were not verified or applied.';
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
    RAISE WARNING 'SKIPPED_STORAGE_HARDENING: table storage.objects does not exist; storage buckets and policies were not verified or applied.';
    RETURN;
  END IF;

  -- Supabase owns storage.objects with supabase_storage_admin. Never alter managed
  -- Storage metadata or policies when current_user lacks ownership privileges.
  IF COALESCE(v_can_manage_storage, FALSE) THEN
    -- Ensure product-images bucket exists with 5MB limit and image MIME restrictions
    INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    VALUES (
      'product-images',
      'product-images',
      true,
      5242880, -- 5 MB
      ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif']
    )
    ON CONFLICT (id) DO UPDATE SET
      public = true,
      file_size_limit = 5242880,
      allowed_mime_types = ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif'];

    -- Enable RLS on storage.objects
    ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;

    -- 1. Public Read: Anyone can view product images
    DROP POLICY IF EXISTS "Public can view product images" ON storage.objects;
    CREATE POLICY "Public can view product images"
      ON storage.objects FOR SELECT
      USING (bucket_id = 'product-images');

    -- 2. Approved Seller Upload: Only approved sellers in their own auth.uid() folder
    DROP POLICY IF EXISTS "Approved sellers upload product images" ON storage.objects;
    CREATE POLICY "Approved sellers upload product images"
      ON storage.objects FOR INSERT TO authenticated
      WITH CHECK (
        bucket_id = 'product-images'
        AND (storage.foldername(name))[1] = auth.uid()::text
        AND EXISTS (
          SELECT 1 FROM public.seller_shops
          WHERE owner_id = auth.uid() AND approval_status = 'approved'
        )
      );

    -- 3. Approved Seller Update: Only approved sellers in their own auth.uid() folder
    DROP POLICY IF EXISTS "Approved sellers update own product images" ON storage.objects;
    CREATE POLICY "Approved sellers update own product images"
      ON storage.objects FOR UPDATE TO authenticated
      USING (
        bucket_id = 'product-images'
        AND (storage.foldername(name))[1] = auth.uid()::text
        AND EXISTS (
          SELECT 1 FROM public.seller_shops
          WHERE owner_id = auth.uid() AND approval_status = 'approved'
        )
      )
      WITH CHECK (
        bucket_id = 'product-images'
        AND (storage.foldername(name))[1] = auth.uid()::text
        AND EXISTS (
          SELECT 1 FROM public.seller_shops
          WHERE owner_id = auth.uid() AND approval_status = 'approved'
        )
      );

    -- 4. Approved Seller Delete: Only approved sellers in their own auth.uid() folder
    DROP POLICY IF EXISTS "Approved sellers delete own product images" ON storage.objects;
    CREATE POLICY "Approved sellers delete own product images"
      ON storage.objects FOR DELETE TO authenticated
      USING (
        bucket_id = 'product-images'
        AND (storage.foldername(name))[1] = auth.uid()::text
        AND EXISTS (
          SELECT 1 FROM public.seller_shops
          WHERE owner_id = auth.uid() AND approval_status = 'approved'
        )
      );

    -- 5. Admins full management access on product images
    DROP POLICY IF EXISTS "Admins manage all product images" ON storage.objects;
    CREATE POLICY "Admins manage all product images"
      ON storage.objects FOR ALL TO authenticated
      USING (
        bucket_id = 'product-images' AND public.is_sarvex_admin()
      )
      WITH CHECK (
        bucket_id = 'product-images' AND public.is_sarvex_admin()
      );

    -- Ensure seller-kyc-documents bucket exists (PRIVATE bucket for confidential seller KYC documents: PAN, GSTIN, Bank proofs)
    INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    VALUES (
      'seller-kyc-documents',
      'seller-kyc-documents',
      false, -- Strictly private: No public or anonymous read
      10485760, -- 10 MB limit
      ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf']
    )
    ON CONFLICT (id) DO UPDATE SET
      public = false,
      file_size_limit = 10485760,
      allowed_mime_types = ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf'];

    -- 6. Seller KYC Upload: Authenticated sellers can upload KYC proofs only to their own folder
    DROP POLICY IF EXISTS "Sellers upload own KYC documents" ON storage.objects;
    CREATE POLICY "Sellers upload own KYC documents"
      ON storage.objects FOR INSERT TO authenticated
      WITH CHECK (
        bucket_id = 'seller-kyc-documents'
        AND (storage.foldername(name))[1] = auth.uid()::text
      );

    -- 7. Seller KYC View: Authenticated sellers can view only their own uploaded KYC documents
    DROP POLICY IF EXISTS "Sellers view own KYC documents" ON storage.objects;
    CREATE POLICY "Sellers view own KYC documents"
      ON storage.objects FOR SELECT TO authenticated
      USING (
        bucket_id = 'seller-kyc-documents'
        AND (storage.foldername(name))[1] = auth.uid()::text
      );

    -- 8. Seller KYC Update: Authenticated sellers can update their own KYC documents before approval
    DROP POLICY IF EXISTS "Sellers update own KYC documents" ON storage.objects;
    CREATE POLICY "Sellers update own KYC documents"
      ON storage.objects FOR UPDATE TO authenticated
      USING (
        bucket_id = 'seller-kyc-documents'
        AND (storage.foldername(name))[1] = auth.uid()::text
        AND NOT EXISTS (
          SELECT 1 FROM public.seller_shops
          WHERE owner_id = auth.uid() AND approval_status = 'approved'
        )
      )
      WITH CHECK (
        bucket_id = 'seller-kyc-documents'
        AND (storage.foldername(name))[1] = auth.uid()::text
        AND NOT EXISTS (
          SELECT 1 FROM public.seller_shops
          WHERE owner_id = auth.uid() AND approval_status = 'approved'
        )
      );

    -- 9. Seller KYC Delete: Authenticated sellers can delete their own KYC documents before approval
    DROP POLICY IF EXISTS "Sellers delete own KYC documents" ON storage.objects;
    CREATE POLICY "Sellers delete own KYC documents"
      ON storage.objects FOR DELETE TO authenticated
      USING (
        bucket_id = 'seller-kyc-documents'
        AND (storage.foldername(name))[1] = auth.uid()::text
        AND NOT EXISTS (
          SELECT 1 FROM public.seller_shops
          WHERE owner_id = auth.uid() AND approval_status = 'approved'
        )
      );

    -- 10. Admins manage all KYC documents
    DROP POLICY IF EXISTS "Admins manage all KYC documents" ON storage.objects;
    CREATE POLICY "Admins manage all KYC documents"
      ON storage.objects FOR ALL TO authenticated
      USING (
        bucket_id = 'seller-kyc-documents' AND public.is_sarvex_admin()
      )
      WITH CHECK (
        bucket_id = 'seller-kyc-documents' AND public.is_sarvex_admin()
      );
  ELSE
    RAISE WARNING 'SKIPPED_STORAGE_HARDENING: storage.objects is owned by "%" (current role "%"); skipped Storage bucket metadata, RLS enablement, and storage.objects policy updates. Configure and verify Storage buckets and policies manually in Supabase Dashboard.',
      COALESCE(v_storage_owner, 'unknown'), current_user;
  END IF;
END $$;

-- Harden the legacy timestamp trigger function flagged by Supabase Security Advisor.
-- This is safe for the existing no-argument trigger function and keeps object lookup deterministic.
DO $sarvex_harden_search_path$
BEGIN
  IF to_regprocedure('public.set_updated_at()') IS NOT NULL THEN
    EXECUTE 'ALTER FUNCTION public.set_updated_at() SET search_path = pg_catalog, public, pg_temp';
  END IF;
END
$sarvex_harden_search_path$;

COMMIT;
