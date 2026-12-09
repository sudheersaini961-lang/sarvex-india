-- ============================================================================
-- SARVEX CI-ONLY LEGACY SCHEMA BASELINE
-- Simulates an existing pre-migration database with legacy tables, legacy
-- check constraints, legacy views, a RESTRICTIVE policy, and pre-existing rows
-- to verify zero-data-loss evolution when supabase-production-migration.sql runs.
-- ============================================================================

INSERT INTO auth.users (id, email, email_confirmed_at, raw_user_meta_data)
VALUES
  ('11111111-1111-4111-8111-111111111101', 'legacy-buyer@example.test', NOW(), '{"full_name":"Legacy Buyer"}'::jsonb),
  ('11111111-1111-4111-8111-111111111102', 'legacy-seller@example.test', NOW(), '{"full_name":"Legacy Seller"}'::jsonb)
ON CONFLICT (id) DO NOTHING;

-- Legacy customer_profiles (owner_id NOT NULL UNIQUE, fewer profile columns)
CREATE TABLE public.customer_profiles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_id UUID UNIQUE NOT NULL,
  display_name TEXT,
  account_role TEXT DEFAULT 'customer' CHECK (account_role IN ('customer', 'seller', 'admin')),
  created_at TIMESTAMPTZ DEFAULT NOW()
);

-- Legacy seller_shops (3-value approval_status, 0 default commission_rate)
CREATE TABLE public.seller_shops (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_id UUID NOT NULL,
  shop_name TEXT NOT NULL,
  approval_status TEXT DEFAULT 'pending' CHECK (approval_status IN ('pending', 'approved', 'rejected')),
  commission_rate NUMERIC DEFAULT 0,
  created_at TIMESTAMPTZ DEFAULT NOW()
);

-- Legacy products (missing mrp, discount_percent, is_featured, badge, rating_count)
CREATE TABLE public.products (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_shop_id UUID REFERENCES public.seller_shops(id) ON DELETE CASCADE,
  product_name TEXT NOT NULL,
  description TEXT,
  price_inr NUMERIC NOT NULL CHECK (price_inr >= 0),
  category TEXT NOT NULL,
  stock_quantity INTEGER DEFAULT 0 CHECK (stock_quantity >= 0),
  image_url TEXT,
  rating NUMERIC DEFAULT 0.0 CHECK (rating >= 0 AND rating <= 5),
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- Legacy cart_items
CREATE TABLE public.cart_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_id UUID NOT NULL,
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE CASCADE,
  quantity INTEGER DEFAULT 1 CHECK (quantity > 0),
  created_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE (owner_id, product_id)
);

-- Legacy orders (missing order_code, customer_email, updated_at)
CREATE TABLE public.orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_id UUID,
  customer_name TEXT NOT NULL,
  customer_phone TEXT NOT NULL,
  shipping_address TEXT NOT NULL,
  city TEXT NOT NULL,
  state TEXT NOT NULL,
  pincode TEXT NOT NULL,
  total_amount NUMERIC NOT NULL CHECK (total_amount >= 0),
  status TEXT DEFAULT 'placed',
  created_at TIMESTAMPTZ DEFAULT NOW()
);

-- Legacy order_items (5-value item_status, missing commission columns)
CREATE TABLE public.order_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id UUID NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  product_id UUID REFERENCES public.products(id) ON DELETE SET NULL,
  seller_shop_id UUID REFERENCES public.seller_shops(id) ON DELETE SET NULL,
  product_name TEXT NOT NULL,
  price_inr NUMERIC NOT NULL CHECK (price_inr >= 0),
  quantity INTEGER NOT NULL CHECK (quantity > 0),
  item_status TEXT DEFAULT 'placed' CHECK (item_status IN ('placed', 'confirmed', 'shipped', 'delivered', 'cancelled'))
);

-- Legacy reviews & wishlist_items & categories
CREATE TABLE public.reviews (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE CASCADE,
  customer_id UUID NOT NULL,
  customer_name TEXT NOT NULL,
  customer_city TEXT,
  rating INTEGER NOT NULL CHECK (rating >= 1 AND rating <= 5),
  title TEXT NOT NULL,
  comment TEXT NOT NULL,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE (product_id, customer_id)
);

CREATE TABLE public.wishlist_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_id UUID NOT NULL,
  product_id UUID NOT NULL REFERENCES public.products(id) ON DELETE CASCADE,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE (owner_id, product_id)
);

CREATE TABLE public.categories (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  slug TEXT UNIQUE NOT NULL,
  icon TEXT,
  image_url TEXT,
  item_count INTEGER DEFAULT 0
);

-- Legacy RESTRICTIVE policy to confirm migration Section 2 preserves RESTRICTIVE policies
ALTER TABLE public.categories ENABLE ROW LEVEL SECURITY;
CREATE POLICY "CI preserved restrictive guard"
  ON public.categories AS RESTRICTIVE FOR ALL
  USING (true);

-- Legacy views with different column lists (verifies dependency-safe replacement)
CREATE VIEW public.profiles AS
  SELECT id, owner_id FROM public.customer_profiles;

CREATE VIEW public.sellers AS
  SELECT id, shop_name FROM public.seller_shops WHERE approval_status = 'approved';

-- Legacy starter-schema timestamp trigger without pinned search_path (hardened by V4 at end)
CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS trigger
LANGUAGE plpgsql
AS $legacy_ts$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$legacy_ts$;

-- Pre-existing non-production test records that must survive migration intact
INSERT INTO public.customer_profiles (id, owner_id, display_name, account_role)
VALUES
  ('22222222-2222-4222-8222-222222222201', '11111111-1111-4111-8111-111111111101', 'Legacy Buyer', 'customer'),
  ('22222222-2222-4222-8222-222222222202', '11111111-1111-4111-8111-111111111102', 'Legacy Seller', 'customer');

INSERT INTO public.seller_shops (id, owner_id, shop_name, approval_status, commission_rate)
VALUES
  ('33333333-3333-4333-8333-333333333301', '11111111-1111-4111-8111-111111111102', 'Legacy Craft Store', 'approved', 10.0);

INSERT INTO public.products (id, seller_shop_id, product_name, price_inr, category, stock_quantity)
VALUES
  ('44444444-4444-4444-8444-444444444401', '33333333-3333-4333-8333-333333333301', 'Legacy Brass Lamp', 750, 'Home', 12);

INSERT INTO public.cart_items (id, owner_id, product_id, quantity)
VALUES
  ('55555555-5555-4555-8555-555555555501', '11111111-1111-4111-8111-111111111101', '44444444-4444-4444-8444-444444444401', 2);

INSERT INTO public.orders (id, customer_id, customer_name, customer_phone, shipping_address, city, state, pincode, total_amount, status)
VALUES
  ('66666666-6666-4666-8666-666666666601', '11111111-1111-4111-8111-111111111101', 'Legacy Buyer', '9000000001', '42 Old Market Road', 'Jaipur', 'Rajasthan', '302001', 750, 'placed');

INSERT INTO public.order_items (id, order_id, product_id, seller_shop_id, product_name, price_inr, quantity, item_status)
VALUES
  ('77777777-7777-4777-8777-777777777701', '66666666-6666-4666-8666-666666666601', '44444444-4444-4444-8444-444444444401', '33333333-3333-4333-8333-333333333301', 'Legacy Brass Lamp', 750, 1, 'placed');
