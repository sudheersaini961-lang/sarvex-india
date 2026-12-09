-- ============================================================================
-- SARVEX INDIA: FORWARD-ONLY FINAL HARDENING MIGRATION (V4.1.3)
-- Unique chronological migration ID: 20261201071500
-- Applies idempotently atop V4 + V4.1 + V4.1.1 + V4.1.2 without modifying
-- any immutable V3, V4, V4.1, V4.1.1, or V4.1.2 baseline file.
--
-- Purpose:
--   1. Harden public.vote_review_helpful(UUID):
--      - Require marketplace_writes_enabled = TRUE (42501 fail-closed)
--      - Reject SERVICE_ROLE, ANON, INVALID_CONTEXT, AUTH_ADMIN (42501)
--      - Revoke EXECUTE from PUBLIC, anon, service_role (grant authenticated only)
--   2. Harden public.claim_sarvex_admin_seat():
--      - Require marketplace_writes_enabled = TRUE (42501 fail-closed)
--      - Reject SERVICE_ROLE, ANON, INVALID_CONTEXT, AUTH_ADMIN (42501)
--      - Verify auth.users row is not soft-deleted (deleted_at IS NULL)
--      - Revoke EXECUTE from PUBLIC, anon, service_role (grant authenticated only)
--   3. Tighten public.can_write_marketplace_storage_object(TEXT):
--      - Deny unknown/arbitrary bucket IDs (fail-closed FALSE instead of TRUE)
--      - For 'product-images': require approved, non-archived owned shop
--      - For 'seller-kyc-documents': require authenticated user without an archived shop
--      - Keep ADMIN_HUMAN and DBA_DIRECT access when writes are enabled
--      - Keep EXECUTE revoked from PUBLIC, anon, service_role
--   4. Does NOT alter sarvex_internal.marketplace_runtime_controls (remains FALSE).
-- ============================================================================

BEGIN;

-- ============================================================================
-- 1. HARDEN public.vote_review_helpful(UUID)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.vote_review_helpful(p_review_id UUID)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
DECLARE
  v_ctx       TEXT;
  v_uid       UUID;
  v_author_id UUID;
  v_vote_id   UUID;
  new_count   INTEGER;
BEGIN
  IF NOT sarvex_internal.is_marketplace_writes_enabled() THEN
    RAISE EXCEPTION 'SARVEX MAINTENANCE MODE: Marketplace writes are currently frozen pending verification.'
      USING ERRCODE = '42501';
  END IF;

  v_ctx := sarvex_internal.resolve_caller_context();
  IF v_ctx IN ('SERVICE_ROLE', 'ANON', 'INVALID_CONTEXT', 'AUTH_ADMIN') THEN
    RAISE EXCEPTION 'Security Exception: Caller context "%" is not permitted to vote on reviews.', v_ctx
      USING ERRCODE = '42501';
  END IF;

  v_uid := auth.uid();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required to vote on reviews.'
      USING ERRCODE = '42501';
  END IF;

  IF p_review_id IS NULL THEN
    RAISE EXCEPTION 'Review ID is required.'
      USING ERRCODE = '22023';
  END IF;

  -- Verify target review exists, lock row, and prevent author self-voting
  SELECT customer_id INTO v_author_id
  FROM public.reviews
  WHERE id = p_review_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Review not found.'
      USING ERRCODE = '22023';
  END IF;

  IF v_author_id = v_uid THEN
    RAISE EXCEPTION 'Authors cannot vote their own reviews as helpful.'
      USING ERRCODE = '42501';
  END IF;

  -- Atomic INSERT with duplicate prevention (ON CONFLICT DO NOTHING)
  INSERT INTO public.review_helpful_votes (id, review_id, user_id, created_at)
  VALUES (gen_random_uuid(), p_review_id, v_uid, NOW())
  ON CONFLICT (review_id, user_id) DO NOTHING
  RETURNING id INTO v_vote_id;

  IF v_vote_id IS NULL THEN
    RAISE EXCEPTION 'You have already voted this review as helpful.'
      USING ERRCODE = '23505';
  END IF;

  -- Authoritative helpful_count synchronized by trg_sync_review_helpful_count
  SELECT helpful_count INTO new_count
  FROM public.reviews
  WHERE id = p_review_id;

  RETURN COALESCE(new_count, 0);
END;
$$;

ALTER FUNCTION public.vote_review_helpful(UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.vote_review_helpful(UUID) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.vote_review_helpful(UUID) TO authenticated;

-- ============================================================================
-- 2. HARDEN public.claim_sarvex_admin_seat()
-- ============================================================================
CREATE OR REPLACE FUNCTION public.claim_sarvex_admin_seat()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sarvex_internal, public, auth, pg_temp
AS $$
DECLARE
  v_ctx              TEXT;
  v_caller_uid       UUID;
  v_caller_email     TEXT;
  v_norm_email       TEXT;
  v_email_confirmed  TIMESTAMPTZ;
  v_existing_seat_id UUID;
  v_target_seat_id   UUID;
  v_updated_rows     INT;
BEGIN
  IF NOT sarvex_internal.is_marketplace_writes_enabled() THEN
    RAISE EXCEPTION 'SARVEX MAINTENANCE MODE: Marketplace writes are currently frozen pending verification.'
      USING ERRCODE = '42501';
  END IF;

  v_ctx := sarvex_internal.resolve_caller_context();
  IF v_ctx IN ('SERVICE_ROLE', 'ANON', 'INVALID_CONTEXT', 'AUTH_ADMIN') THEN
    RAISE EXCEPTION 'Security Exception: Caller context "%" is not permitted to claim an administrator seat.', v_ctx
      USING ERRCODE = '42501';
  END IF;

  v_caller_uid := auth.uid();
  IF v_caller_uid IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Authentication required', 'code', '42501');
  END IF;

  -- Fetch trusted email and confirmed timestamp from non-deleted auth.users record
  SELECT email, email_confirmed_at
  INTO v_caller_email, v_email_confirmed
  FROM auth.users
  WHERE id = v_caller_uid
    AND deleted_at IS NULL;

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

  -- Synchronize customer profile account_role with confirmed admin status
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
REVOKE ALL ON FUNCTION public.claim_sarvex_admin_seat() FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.claim_sarvex_admin_seat() TO authenticated;

-- ============================================================================
-- 3. TIGHTEN public.can_write_marketplace_storage_object(TEXT)
--    Explicitly allowlists 'product-images' and 'seller-kyc-documents' only,
--    blocks archived sellers on KYC bucket, and fails closed on unknown buckets.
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

  -- Fail closed on NULL or any unrecognized storage bucket ID for ALL caller contexts
  IF p_bucket_id IS NULL OR p_bucket_id NOT IN ('product-images', 'seller-kyc-documents') THEN
    RETURN FALSE;
  END IF;

  v_ctx := sarvex_internal.resolve_caller_context();
  IF v_ctx IN ('SERVICE_ROLE', 'ANON', 'INVALID_CONTEXT', 'AUTH_ADMIN') THEN
    RETURN FALSE;
  END IF;

  IF v_ctx IN ('DBA_DIRECT', 'ADMIN_HUMAN') THEN
    RETURN TRUE;
  END IF;

  IF auth.uid() IS NULL THEN
    RETURN FALSE;
  END IF;

  IF p_bucket_id = 'product-images' THEN
    RETURN EXISTS (
      SELECT 1
      FROM public.seller_shops s
      WHERE s.owner_id = auth.uid()
        AND s.approval_status = 'approved'
        AND COALESCE(s.is_archived, FALSE) = FALSE
    );
  END IF;

  IF p_bucket_id = 'seller-kyc-documents' THEN
    RETURN NOT EXISTS (
      SELECT 1
      FROM public.seller_shops s
      WHERE s.owner_id = auth.uid()
        AND COALESCE(s.is_archived, FALSE) = TRUE
    );
  END IF;

  RETURN FALSE;
END;
$$;

ALTER FUNCTION public.can_write_marketplace_storage_object(TEXT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.can_write_marketplace_storage_object(TEXT) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.can_write_marketplace_storage_object(TEXT) TO authenticated;

COMMIT;
