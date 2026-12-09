-- ============================================================================
-- SARVEX CI AUTHENTIC V3 SEED — SESSION 1 (PART 1)
-- Executes against authentic V3 #1..#5 schema in a dedicated psql session.
--
-- TWO-SESSION GUC RULE (PostgreSQL 15/16/17 C-verified):
--   1. All postgres seed operations run strictly BEFORE touching any
--      request.jwt.claim.* custom GUC, while current_setting(..., true) IS NULL.
--   2. Then switches via SET LOCAL ROLE authenticated + SELECT set_config(...)
--      inside the same transaction to insert the verified-buyer review
--      through protect_and_verify_review() & trg_sync_product_reviews.
--   3. Emits SEED_S1_PID=<pg_backend_pid()>, commits, and exits psql so
--      Session 2 (06b) starts with genuinely NULL custom GUCs.
-- ============================================================================

BEGIN;

DO $s1_precheck$
BEGIN
  IF current_user <> 'postgres' OR session_user <> 'postgres' THEN
    RAISE EXCEPTION 'SEED S1 FAIL: Expected postgres session, got current_user=% session_user=%', current_user, session_user;
  END IF;
  IF current_setting('request.jwt.claim.role', true) IS NOT NULL
     OR current_setting('request.jwt.claim.sub', true) IS NOT NULL
     OR current_setting('request.jwt.claims', true) IS NOT NULL THEN
    RAISE EXCEPTION 'SEED S1 FAIL: request.jwt.claim.* already initialized before postgres seed operations';
  END IF;
  IF NOT public.is_sarvex_admin() THEN
    RAISE EXCEPTION 'SEED S1 FAIL: public.is_sarvex_admin() must be TRUE for untouched postgres session';
  END IF;
END $s1_precheck$;

-- 1. Seed synthetic test identities in auth.users
--    (fires on_auth_user_created_sarvex -> auto-provisions customer_profiles)
INSERT INTO auth.users (id, email, email_confirmed_at, raw_user_meta_data)
VALUES
  ('88000000-0000-4800-8800-000000000001', 'v3-admin@example.test',  NOW(), '{"full_name":"V3 Fixture Admin"}'::jsonb),
  ('88000000-0000-4800-8800-000000000002', 'v3-seller@example.test', NOW(), '{"full_name":"V3 Fixture Seller"}'::jsonb),
  ('88000000-0000-4800-8800-000000000003', 'v3-buyer@example.test',  NOW(), '{"full_name":"V3 Fixture Buyer"}'::jsonb)
ON CONFLICT (id) DO NOTHING;

DO $s1_auth_trg_check$
DECLARE
  v_cnt integer;
BEGIN
  SELECT count(*) INTO v_cnt
  FROM public.customer_profiles
  WHERE owner_id IN (
    '88000000-0000-4800-8800-000000000001'::uuid,
    '88000000-0000-4800-8800-000000000002'::uuid,
    '88000000-0000-4800-8800-000000000003'::uuid
  ) AND account_role = 'customer';
  IF v_cnt <> 3 THEN
    RAISE EXCEPTION 'SEED S1 FAIL: on_auth_user_created_sarvex provisioned %/3 profiles', v_cnt;
  END IF;
END $s1_auth_trg_check$;

-- 2. Bind first admin in sarvex_admin_allowlist and assign deterministic profile IDs/roles
INSERT INTO public.sarvex_admin_allowlist (id, user_id, email)
VALUES (
  '88000000-0000-4800-8800-000000000010',
  '88000000-0000-4800-8800-000000000001',
  'v3-admin@example.test'
);

INSERT INTO public.customer_profiles (id, owner_id, display_name, account_role, email, city, state, pincode)
VALUES
  ('88000000-0000-4800-8800-000000000021', '88000000-0000-4800-8800-000000000001', 'V3 Fixture Admin',  'admin',    'v3-admin@example.test',  'Delhi',     'Delhi',     '110001'),
  ('88000000-0000-4800-8800-000000000022', '88000000-0000-4800-8800-000000000002', 'V3 Fixture Seller', 'seller',   'v3-seller@example.test', 'Jaipur',    'Rajasthan', '302001'),
  ('88000000-0000-4800-8800-000000000023', '88000000-0000-4800-8800-000000000003', 'V3 Fixture Buyer',  'customer', 'v3-buyer@example.test',  'Bengaluru', 'Karnataka', '560001')
ON CONFLICT (owner_id) DO UPDATE SET
  id           = EXCLUDED.id,
  display_name = EXCLUDED.display_name,
  account_role = EXCLUDED.account_role,
  email        = EXCLUDED.email,
  city         = EXCLUDED.city,
  state        = EXCLUDED.state,
  pincode      = EXCLUDED.pincode;

-- 3. Seed approved & pending seller_shops (V3 pre-V4 columns; no kyc_document_path yet)
INSERT INTO public.seller_shops (
  id, owner_id, shop_name, approval_status, owner_name, phone, email,
  city, state, pincode, pickup_address, upi_id, bank_account, ifsc_code,
  commission_rate, rating
) VALUES
  (
    '88000000-0000-4800-8800-000000000031',
    '88000000-0000-4800-8800-000000000002',
    'V3 Heritage Looms', 'approved', 'V3 Fixture Seller', '9800000002', 'v3-seller@example.test',
    'Jaipur', 'Rajasthan', '302001', '12 Johari Bazar', 'v3seller@upi', 'ACCTV3000111', 'SBIN0003333',
    10.0, 5.0
  ),
  (
    '88000000-0000-4800-8800-000000000032',
    '88000000-0000-4800-8800-000000000003',
    'V3 Pending Craft', 'pending', 'V3 Fixture Buyer', '9800000003', 'v3-buyer@example.test',
    'Bengaluru', 'Karnataka', '560001', '88 MG Road', 'v3pending@upi', 'ACCTV3000222', 'SBIN0004444',
    10.0, 0.0
  );

-- 4. Seed categories, products, cart_items, wishlist_items, delivered order, and storage.objects
INSERT INTO public.categories (id, name, slug, icon, item_count)
VALUES ('home-kitchen', 'Home & Kitchen', 'home-kitchen', 'Home', 1);

INSERT INTO public.products (
  id, seller_shop_id, product_name, description, price_inr, mrp,
  category, stock_quantity, discount_percent, rating, rating_count
) VALUES (
  '88000000-0000-4800-8800-000000000041',
  '88000000-0000-4800-8800-000000000031',
  'V3 Copper Pot',
  'Hand-hammered baseline fixture product',
  1200, 1500, 'home-kitchen', 15, 20, 0.0, 0
);

INSERT INTO public.cart_items (id, owner_id, product_id, quantity)
VALUES (
  '88000000-0000-4800-8800-000000000051',
  '88000000-0000-4800-8800-000000000003',
  '88000000-0000-4800-8800-000000000041',
  2
);

INSERT INTO public.wishlist_items (id, owner_id, product_id)
VALUES (
  '88000000-0000-4800-8800-000000000052',
  '88000000-0000-4800-8800-000000000003',
  '88000000-0000-4800-8800-000000000041'
);

INSERT INTO public.orders (
  id, order_code, customer_id, customer_name, customer_phone, customer_email,
  shipping_address, city, state, pincode, total_amount, payment_method, status
) VALUES (
  '88000000-0000-4800-8800-000000000061',
  'SRX-261120-V3BASELINE1',
  '88000000-0000-4800-8800-000000000003',
  'V3 Fixture Buyer', '9800000003', 'v3-buyer@example.test',
  '88 MG Road, Indiranagar', 'Bengaluru', 'Karnataka', '560001',
  1200, 'cod', 'delivered'
);

INSERT INTO public.order_items (
  id, order_id, product_id, seller_shop_id, product_name, price_inr, quantity,
  commission_rate, commission_amount, seller_payable_amount, item_status
) VALUES (
  '88000000-0000-4800-8800-000000000071',
  '88000000-0000-4800-8800-000000000061',
  '88000000-0000-4800-8800-000000000041',
  '88000000-0000-4800-8800-000000000031',
  'V3 Copper Pot', 1200, 1, 10.0, 120, 1080, 'delivered'
);

INSERT INTO public.order_idempotency_keys (
  id, idempotency_key, customer_id, order_id, request_hash, response_payload
) VALUES (
  '88000000-0000-4800-8800-000000000081',
  'v3-baseline-idem-001',
  '88000000-0000-4800-8800-000000000003',
  '88000000-0000-4800-8800-000000000061',
  'v3hash001',
  '{"success":true,"order_code":"SRX-261120-V3BASELINE1"}'::jsonb
);

INSERT INTO storage.objects (id, bucket_id, name, owner, metadata)
VALUES
  (
    '88000000-0000-4800-8800-0000000000a1',
    'product-images',
    '88000000-0000-4800-8800-000000000002/v3-copper-pot.png',
    '88000000-0000-4800-8800-000000000002',
    '{"size":1024}'::jsonb
  ),
  (
    '88000000-0000-4800-8800-0000000000a2',
    'seller-kyc-documents',
    '88000000-0000-4800-8800-000000000002/v3-kyc-pan.pdf',
    '88000000-0000-4800-8800-000000000002',
    '{"size":2048}'::jsonb
  );

-- 5. Switch to authenticated verified buyer ONLY AFTER all postgres inserts above
--    Valid top-level SQL only (SELECT set_config(...), never top-level PERFORM).
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.role', 'authenticated', true) AS jwt_role;
SELECT set_config('request.jwt.claim.sub', '88000000-0000-4800-8800-000000000003', true) AS jwt_sub;
SELECT set_config(
  'request.jwt.claims',
  '{"role":"authenticated","sub":"88000000-0000-4800-8800-000000000003"}',
  true
) AS jwt_claims;

-- Insert review as authenticated -> protect_and_verify_review() sets is_verified_buyer=TRUE
-- and trg_sync_product_reviews updates products(rating=5.0, rating_count=1).
INSERT INTO public.reviews (
  id, product_id, customer_id, customer_name, customer_city, rating, title, comment
) VALUES (
  '88000000-0000-4800-8800-000000000091',
  '88000000-0000-4800-8800-000000000041',
  '88000000-0000-4800-8800-000000000003',
  'V3 Fixture Buyer',
  'Bengaluru',
  5,
  'Solid Brassware',
  'Arrived intact'
);

DO $s1_review_verify$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.reviews
    WHERE id = '88000000-0000-4800-8800-000000000091'
      AND customer_id = '88000000-0000-4800-8800-000000000003'
      AND is_verified_buyer = TRUE
      AND helpful_count = 0
  ) THEN
    RAISE EXCEPTION 'SEED S1 FAIL: protect_and_verify_review() did not verify buyer review';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.products
    WHERE id = '88000000-0000-4800-8800-000000000041'
      AND rating = 5.0
      AND rating_count = 1
  ) THEN
    RAISE EXCEPTION 'SEED S1 FAIL: trg_sync_product_reviews did not update product rating/rating_count';
  END IF;
END $s1_review_verify$;

RESET ROLE;

-- Emit Session 1 backend PID cleanly so Session 2 verifies fresh connection
\pset tuples_only on
\pset format unaligned
SELECT 'SEED_S1_PID=' || pg_backend_pid();

COMMIT;
