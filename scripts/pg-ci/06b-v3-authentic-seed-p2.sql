-- ============================================================================
-- SARVEX CI AUTHENTIC V3 SEED — SESSION 2 (PART 2)
-- Must be invoked in a genuinely fresh psql process with -v s1_pid=<pid>.
-- Verifies backend PID changed and request.jwt.claim.* are genuine SQL NULL
-- (never relying on RESET / DISCARD ALL / set_config(NULL) in-session).
-- ============================================================================

BEGIN;

-- Record Session 1 PID safely using a separate non-JWT GUC namespace
SELECT set_config('sarvex.ci_s1_pid', :'s1_pid', true) AS s1_pid_recorded;

DO $s2_guc_verify$
DECLARE
  v_s1_pid integer;
BEGIN
  v_s1_pid := NULLIF(trim(COALESCE(current_setting('sarvex.ci_s1_pid', true), '')), '')::integer;
  IF v_s1_pid IS NULL OR v_s1_pid <= 0 THEN
    RAISE EXCEPTION 'SEED S2 FAIL: Missing or invalid Session 1 PID (got %)', v_s1_pid;
  END IF;

  IF pg_backend_pid() = v_s1_pid THEN
    RAISE EXCEPTION 'SEED S2 FAIL: Executed in same backend PID % as Session 1; fresh connection required', v_s1_pid;
  END IF;

  IF current_user <> 'postgres' OR session_user <> 'postgres' THEN
    RAISE EXCEPTION 'SEED S2 FAIL: Expected postgres session, got current_user=% session_user=%', current_user, session_user;
  END IF;

  IF current_setting('request.jwt.claim.role', true) IS NOT NULL
     OR current_setting('request.jwt.claim.sub', true) IS NOT NULL
     OR current_setting('request.jwt.claims', true) IS NOT NULL THEN
    RAISE EXCEPTION 'SEED S2 FAIL: request.jwt.claim.* is NOT SQL NULL (role=%, sub=%, claims=%)',
      current_setting('request.jwt.claim.role', true),
      current_setting('request.jwt.claim.sub', true),
      current_setting('request.jwt.claims', true);
  END IF;

  IF NOT public.is_sarvex_admin() THEN
    RAISE EXCEPTION 'SEED S2 FAIL: public.is_sarvex_admin() returned FALSE in fresh postgres session';
  END IF;
END $s2_guc_verify$;

-- Insert review helpful vote as postgres -> trg_sync_review_helpful_count increments helpful_count to 1
INSERT INTO public.review_helpful_votes (id, review_id, user_id)
VALUES (
  '88000000-0000-4800-8800-000000000092',
  '88000000-0000-4800-8800-000000000091',
  '88000000-0000-4800-8800-000000000002'
);

-- Verify complete post-seed authentic V3 state before V4 migration runs
DO $s2_post_seed_verify$
BEGIN
  IF (SELECT count(*) FROM public.sarvex_admin_allowlist) <> 1
     OR (SELECT count(*) FROM public.customer_profiles) <> 3
     OR (SELECT count(*) FROM public.seller_shops) <> 2
     OR (SELECT count(*) FROM public.categories) <> 1
     OR (SELECT count(*) FROM public.products) <> 1
     OR (SELECT count(*) FROM public.cart_items) <> 1
     OR (SELECT count(*) FROM public.wishlist_items) <> 1
     OR (SELECT count(*) FROM public.orders) <> 1
     OR (SELECT count(*) FROM public.order_items) <> 1
     OR (SELECT count(*) FROM public.order_idempotency_keys) <> 1
     OR (SELECT count(*) FROM public.reviews) <> 1
     OR (SELECT count(*) FROM public.review_helpful_votes) <> 1
     OR (SELECT count(*) FROM storage.buckets) <> 2
     OR (SELECT count(*) FROM storage.objects) <> 2 THEN
    RAISE EXCEPTION 'SEED S2 FAIL: Post-seed row counts mismatched expected authentic V3 fixture totals';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.reviews
    WHERE id = '88000000-0000-4800-8800-000000000091'
      AND is_verified_buyer = TRUE
      AND helpful_count = 1
  ) THEN
    RAISE EXCEPTION 'SEED S2 FAIL: trg_sync_review_helpful_count did not update reviews.helpful_count to 1';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.products
    WHERE id = '88000000-0000-4800-8800-000000000041'
      AND rating = 5.0
      AND rating_count = 1
  ) THEN
    RAISE EXCEPTION 'SEED S2 FAIL: products rating/rating_count mismatch before V4 upgrade';
  END IF;

  RAISE NOTICE 'AUTHENTIC V3 SEED SESSION 2 PASSED (fresh PID %, genuine NULL GUCs, all 12 tables + storage seeded).', pg_backend_pid();
END $s2_post_seed_verify$;

COMMIT;
