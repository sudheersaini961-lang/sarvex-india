#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

export PGHOST="${PGHOST:-127.0.0.1}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-postgres}"
export PGDATABASE="${PGDATABASE:-postgres}"

PSQL_BASE=(psql -X -v ON_ERROR_STOP=1 --no-psqlrc)

log() {
  printf '[pg-ci] %s\n' "$*"
}

fail() {
  printf '::error::[pg-ci] %s\n' "$*" >&2
  exit 1
}

REQUIRED_SQL_FILES=(
  "supabase-production-migration.sql"
  "supabase-schema.sql"
  "scripts/pg-ci/00-supabase-runtime-stub.sql"
  "scripts/pg-ci/01-legacy-baseline.sql"
  "scripts/pg-ci/02-security-and-functional-tests.sql"
  "scripts/pg-ci/03-negative-tamper-tests.sql"
  "scripts/pg-ci/05-v3-authentic-pre-v4-asserts.sql"
  "scripts/pg-ci/06a-v3-authentic-seed-p1.sql"
  "scripts/pg-ci/06b-v3-authentic-seed-p2.sql"
  "scripts/pg-ci/07-v4-authentic-post-asserts.sql"
  "scripts/pg-ci/v3-authentic/01_supabase-production-migration.sql"
  "scripts/pg-ci/v3-authentic/02_supabase-production-security-followup.sql"
  "scripts/pg-ci/v3-authentic/03_20261120090000_sarvex_security_remediation_v3.sql"
  "scripts/pg-ci/v3-authentic/04_20261120100000_sarvex_first_admin_bootstrap.sql"
  "scripts/pg-ci/v3-authentic/05_20261120110000_sarvex_performance_tuning_v1.sql"
  "supabase-production-migration-v4_1.sql"
  "supabase-production-migration-v4_1_1.sql"
  "20261201065641_sarvex_storage_policy_repair_v4_1_2.sql"
  "20261201071500_sarvex_final_hardening_v4_1_3.sql"
  "20261201073500_sarvex_storage_fail_closed_v4_1_4.sql"
  "20261201080000_sarvex_storage_hardening_v4_1_5.sql"
  "scripts/pg-ci/08-v4_1-security-functional-tests.sql"
  "scripts/pg-ci/09-v4_1-concurrency-lock-tests.sql"
  "scripts/pg-ci/10-v4_1-post-asserts.sql"
  "scripts/pg-ci/11-v4_1-bootstrap-zero-admin-test.sql"
)

for req in "${REQUIRED_SQL_FILES[@]}"; do
  if [ ! -f "$req" ]; then
    fail "Missing required SQL or test file: $req"
  fi
done

compute_sha256() {
  local target_file="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$target_file" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$target_file" | awk '{print $1}'
  else
    fail "Neither sha256sum nor shasum is available to verify SQL artifact checksums."
  fi
}

verify_artifact_sha256() {
  local target_file="$1"
  local expected_sha="$2"
  local actual_sha
  actual_sha="$(compute_sha256 "$target_file")"
  if [ "$actual_sha" != "$expected_sha" ]; then
    fail "SHA-256 mismatch for ${target_file}: expected ${expected_sha}, got ${actual_sha}"
  fi
}

log "Verifying SHA-256 checksums of all 25 required SQL artifacts..."
verify_artifact_sha256 "supabase-production-migration.sql" "6d1ec4ee59833a0fde0e18f3354de88245cdf76e7a2c2bdfc61856e9fe4e2df1"
verify_artifact_sha256 "supabase-schema.sql" "c5d88b28637dd7e1526f71b8539c1391f52d0b94d4258744d27ff43c5658ae5e"
verify_artifact_sha256 "scripts/pg-ci/00-supabase-runtime-stub.sql" "1b1aaac763b8e8d59e3ac149e441a4685b6f18cbf1eabf87254204759f52ca11"
verify_artifact_sha256 "scripts/pg-ci/01-legacy-baseline.sql" "3fc33e68302e8136dc0d558f5387b5704d251f34c6ce81782ba13f5e5c7edb1a"
verify_artifact_sha256 "scripts/pg-ci/02-security-and-functional-tests.sql" "826d1501a41a0e8fd06894a6f070fceb24c50345b8edc576e493fcc5218eb967"
verify_artifact_sha256 "scripts/pg-ci/03-negative-tamper-tests.sql" "6cbd62c4292a37ac34873323f3ddb97f570f70726ce725b85e484c0f774c4b05"
verify_artifact_sha256 "scripts/pg-ci/05-v3-authentic-pre-v4-asserts.sql" "36012bf10d4594274654ff7706cac2b4b33869149331c12fd799f81b5a49ecef"
verify_artifact_sha256 "scripts/pg-ci/06a-v3-authentic-seed-p1.sql" "8366d3c60ac8edd142ba4482a11603687a8f46cc083ab4af472862cc843d1487"
verify_artifact_sha256 "scripts/pg-ci/06b-v3-authentic-seed-p2.sql" "1f5e3d69df7c9235797ce4738b27ec019a8610692777deb1e0b76c261f60c33d"
verify_artifact_sha256 "scripts/pg-ci/07-v4-authentic-post-asserts.sql" "f52ce048ee3fd3c5268e4774d0269349053f78363ae1ef5c4609b63ccbc13a2a"
verify_artifact_sha256 "scripts/pg-ci/v3-authentic/01_supabase-production-migration.sql" "9c96e4d6d2c25e50af73b5eb39f90d1e005e6978d09c89e92e29f3d5844ca148"
verify_artifact_sha256 "scripts/pg-ci/v3-authentic/02_supabase-production-security-followup.sql" "e2b6411cf495be832954f812f2dfa786f81d9027c53e269e42e0f71066f19a12"
verify_artifact_sha256 "scripts/pg-ci/v3-authentic/03_20261120090000_sarvex_security_remediation_v3.sql" "c8ddfcff1b2a349c5e1573388c596a300594ef6abee4c17711344b62a7ef908d"
verify_artifact_sha256 "scripts/pg-ci/v3-authentic/04_20261120100000_sarvex_first_admin_bootstrap.sql" "eaf3183ee3e6c874ee7f7dbe795c8b4f14105cba5c57239a66340020d9af6b92"
verify_artifact_sha256 "scripts/pg-ci/v3-authentic/05_20261120110000_sarvex_performance_tuning_v1.sql" "d1c72cc32953be95a8ba672e72e1fd8827a7f6f1124fd7c1e7d539b14b90bdea"
verify_artifact_sha256 "supabase-production-migration-v4_1.sql" "a3119122d1cc6b47e74621fd9095db3b61145d3ca6cceccf9af224e38dcbff03"
verify_artifact_sha256 "supabase-production-migration-v4_1_1.sql" "152094c0c30e8f09e02021b74195f8c503306848dd903b8e1656877180d56202"
verify_artifact_sha256 "20261201065641_sarvex_storage_policy_repair_v4_1_2.sql" "0644189ec35cd7e53ebb7bcf94f499ed273f7f92741836844f753d6dcd270774"
verify_artifact_sha256 "20261201071500_sarvex_final_hardening_v4_1_3.sql" "8684d2276560ee0fb3453f9dfeade7db5cf5538e083dc41aa29d89a659d7b798"
verify_artifact_sha256 "20261201073500_sarvex_storage_fail_closed_v4_1_4.sql" "97374619fe2bb9ab50384aab25e68956a3cf62b95952176f5e305965a5d3c0a9"
verify_artifact_sha256 "20261201080000_sarvex_storage_hardening_v4_1_5.sql" "f22b2ac8b76c58efc00a7db95e31855c93f253a086d30528a599ed6386fa3731"
verify_artifact_sha256 "scripts/pg-ci/08-v4_1-security-functional-tests.sql" "efdd2d361a0bdd2eb3ff8007c126d7f586871bcebd6f526577c95eb8ed0d371e"
verify_artifact_sha256 "scripts/pg-ci/09-v4_1-concurrency-lock-tests.sql" "bff3e8b72aea30b01c130c6d25fe84052652b08202f4e31fbd6ff91ee58505a8"
verify_artifact_sha256 "scripts/pg-ci/10-v4_1-post-asserts.sql" "588f4e80ce084cd30af6274c64ef4e7681283c845c9b925ae02333c11f2d0f13"
verify_artifact_sha256 "scripts/pg-ci/11-v4_1-bootstrap-zero-admin-test.sql" "f61c30e6413db27b97a6ac89d75bbe7f01824193da6aedf591d748d735bdbce6"
log "PASS: All 25 SQL artifact SHA-256 checksums verified."

log "Waiting for PostgreSQL at ${PGHOST}:${PGPORT}..."
for i in $(seq 1 30); do
  if pg_isready -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" >/dev/null 2>&1; then
    break
  fi
  if [ "$i" -eq 30 ]; then
    fail "PostgreSQL server did not become ready in time."
  fi
  sleep 1
done

SERVER_VERSION_NUM="$("${PSQL_BASE[@]}" -d postgres -tAc "SHOW server_version_num;")"
SERVER_MAJOR="$((SERVER_VERSION_NUM / 10000))"
SERVER_VERSION_STR="$("${PSQL_BASE[@]}" -d postgres -tAc "SHOW server_version;")"
log "Connected to PostgreSQL ${SERVER_VERSION_STR} (major=${SERVER_MAJOR})"

if [ -n "${EXPECTED_PG_MAJOR:-}" ] && [ "$SERVER_MAJOR" != "$EXPECTED_PG_MAJOR" ]; then
  fail "PostgreSQL version mismatch: expected major ${EXPECTED_PG_MAJOR}, got ${SERVER_MAJOR}"
fi

RUN_ID="ci_$(date +%Y%m%d_%H%M%S)_$$_${RANDOM}"
FRESH_DB="sarvex_fresh_${RUN_ID}"
LEGACY_DB="sarvex_legacy_${RUN_ID}"
V3_UPGRADE_DB="sarvex_v3_upgrade_${RUN_ID}"
NEGATIVE_DB="sarvex_negative_${RUN_ID}"
SCHEMA_DOC_DB="sarvex_schema_doc_${RUN_ID}"
STORAGE_NEG_DB="sarvex_storage_neg_${RUN_ID}"
ZERO_ADMIN_DB="sarvex_zero_admin_${RUN_ID}"

create_isolated_db() {
  local db_name="$1"
  if [[ ! "$db_name" =~ ^sarvex_[a-z0-9_]+$ ]]; then
    fail "Unsafe isolated database identifier: ${db_name}"
  fi
  log "Creating isolated database ${db_name}..."
  "${PSQL_BASE[@]}" -d postgres -c "CREATE DATABASE \"${db_name}\" OWNER postgres;" >/dev/null
}

run_migration_stack() {
  local db_name="$1"
  local pass_label="$2"
  log "Running supabase-production-migration.sql on ${db_name} (${pass_label})..."
  "${PSQL_BASE[@]}" -d "$db_name" -f "supabase-production-migration.sql"
}

expect_migration_failure() {
  local db_name="$1"
  local test_name="$2"
  local expected_regex="$3"
  local tmp_log
  tmp_log="$(mktemp)"

  set +e
  "${PSQL_BASE[@]}" -d "$db_name" -f "supabase-production-migration.sql" >"$tmp_log" 2>&1
  local rc=$?
  set -e

  if [ "$rc" -eq 0 ]; then
    cat "$tmp_log" >&2
    rm -f "$tmp_log"
    fail "Negative test '${test_name}' unexpectedly SUCCEEDED instead of failing closed!"
  fi

  if ! grep -Eq "$expected_regex" "$tmp_log"; then
    cat "$tmp_log" >&2
    rm -f "$tmp_log"
    fail "Negative test '${test_name}' failed with unexpected error (expected regex: ${expected_regex})"
  fi

  log "PASS (fail-closed verified): ${test_name}"
  rm -f "$tmp_log"
}

# ----------------------------------------------------------------------------
# PHASE 1: Fresh Database Migration + Idempotency + Full Security/Functional Suite
# ----------------------------------------------------------------------------
log "=== PHASE 1: Fresh DB migration & idempotency (PG ${SERVER_MAJOR}) ==="
create_isolated_db "$FRESH_DB"
"${PSQL_BASE[@]}" -d "$FRESH_DB" -f "scripts/pg-ci/00-supabase-runtime-stub.sql"
run_migration_stack "$FRESH_DB" "Run 1 (fresh)"
run_migration_stack "$FRESH_DB" "Run 2 (idempotency)"
"${PSQL_BASE[@]}" -d "$FRESH_DB" -f "scripts/pg-ci/02-security-and-functional-tests.sql"
log "PASS: Phase 1 completed cleanly on PG ${SERVER_MAJOR}."

# ----------------------------------------------------------------------------
# PHASE 2: Legacy Schema Upgrade + Data Preservation + Idempotency + Full Suite
# ----------------------------------------------------------------------------
log "=== PHASE 2: Legacy DB upgrade & zero-data-loss checks (PG ${SERVER_MAJOR}) ==="
create_isolated_db "$LEGACY_DB"
"${PSQL_BASE[@]}" -d "$LEGACY_DB" -f "scripts/pg-ci/00-supabase-runtime-stub.sql"
"${PSQL_BASE[@]}" -d "$LEGACY_DB" -f "scripts/pg-ci/01-legacy-baseline.sql"
run_migration_stack "$LEGACY_DB" "Run 1 (legacy upgrade)"

"${PSQL_BASE[@]}" -d "$LEGACY_DB" <<'SQL'
DO $$
DECLARE
  v_code       TEXT;
  v_cnt        INTEGER;
  v_search_cfg TEXT[];
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.customer_profiles WHERE id = '22222222-2222-4222-8222-222222222201')
     OR NOT EXISTS (SELECT 1 FROM public.seller_shops WHERE id = '33333333-3333-4333-8333-333333333301')
     OR NOT EXISTS (SELECT 1 FROM public.products WHERE id = '44444444-4444-4444-8444-444444444401')
     OR NOT EXISTS (SELECT 1 FROM public.cart_items WHERE id = '55555555-5555-4555-8555-555555555501') THEN
    RAISE EXCEPTION 'UPGRADE FAIL: Pre-existing legacy data rows were lost during migration';
  END IF;

  SELECT order_code INTO v_code FROM public.orders WHERE id = '66666666-6666-4666-8666-666666666601';
  IF v_code IS NULL OR v_code NOT LIKE 'SRX-%' THEN
    RAISE EXCEPTION 'UPGRADE FAIL: Legacy order_code was not backfilled cleanly (got %)', v_code;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'categories'
      AND policyname = 'CI preserved restrictive guard' AND permissive = 'RESTRICTIVE'
  ) THEN
    RAISE EXCEPTION 'UPGRADE FAIL: Existing RESTRICTIVE policy was not preserved';
  END IF;

  SELECT count(*) INTO v_cnt
  FROM pg_constraint
  WHERE conrelid = 'public.seller_shops'::regclass
    AND conname = 'seller_shops_approval_status_check'
    AND pg_get_constraintdef(oid) ILIKE '%suspended%';
  IF v_cnt <> 1 THEN
    RAISE EXCEPTION 'UPGRADE FAIL: seller_shops_approval_status_check not upgraded to include suspended';
  END IF;

  IF to_regprocedure('public.set_updated_at()') IS NULL THEN
    RAISE EXCEPTION 'UPGRADE FAIL: Legacy public.set_updated_at() function unexpectedly missing';
  END IF;
  SELECT proconfig INTO v_search_cfg
  FROM pg_proc
  WHERE oid = to_regprocedure('public.set_updated_at()');
  IF v_search_cfg IS NULL OR NOT EXISTS (
    SELECT 1 FROM unnest(v_search_cfg) AS cfg WHERE cfg = 'search_path=pg_catalog, public, pg_temp'
  ) THEN
    RAISE EXCEPTION 'UPGRADE FAIL: public.set_updated_at() search_path not pinned by V4 (proconfig=%)', v_search_cfg;
  END IF;
END $$;
SQL

run_migration_stack "$LEGACY_DB" "Run 2 (post-upgrade idempotency)"
"${PSQL_BASE[@]}" -d "$LEGACY_DB" -f "scripts/pg-ci/02-security-and-functional-tests.sql"
log "PASS: Phase 2 completed cleanly on PG ${SERVER_MAJOR}."

# ----------------------------------------------------------------------------
# PHASE 2B: Authentic V3 (#1..#5) Upgrade Fixture -> V4 Migration Verification
# Executes exact recovered V3 SQL sources from commit 825689c7, verifies pre-V4
# state (05), seeds via two distinct psql sessions (06a -> 06b) to avoid PG
# custom-GUC placeholder retention, upgrades to V4, verifies post-V4 invariants
# (07), confirms idempotency, and runs full security & functional tests (02).
# ----------------------------------------------------------------------------
log "=== PHASE 2B: Authentic V3 (#1..#5) upgrade fixture & idempotency (PG ${SERVER_MAJOR}) ==="
create_isolated_db "$V3_UPGRADE_DB"
"${PSQL_BASE[@]}" -d "$V3_UPGRADE_DB" -f "scripts/pg-ci/00-supabase-runtime-stub.sql"
"${PSQL_BASE[@]}" -d "$V3_UPGRADE_DB" -f "scripts/pg-ci/v3-authentic/01_supabase-production-migration.sql"
"${PSQL_BASE[@]}" -d "$V3_UPGRADE_DB" -f "scripts/pg-ci/v3-authentic/02_supabase-production-security-followup.sql"
"${PSQL_BASE[@]}" -d "$V3_UPGRADE_DB" -f "scripts/pg-ci/v3-authentic/03_20261120090000_sarvex_security_remediation_v3.sql"
"${PSQL_BASE[@]}" -d "$V3_UPGRADE_DB" -f "scripts/pg-ci/v3-authentic/04_20261120100000_sarvex_first_admin_bootstrap.sql"
"${PSQL_BASE[@]}" -d "$V3_UPGRADE_DB" -f "scripts/pg-ci/v3-authentic/05_20261120110000_sarvex_performance_tuning_v1.sql"
"${PSQL_BASE[@]}" -d "$V3_UPGRADE_DB" -f "scripts/pg-ci/05-v3-authentic-pre-v4-asserts.sql"

log "Running authentic V3 seed Session 1 (06a)..."
seed_s1_log="$(mktemp)"
trap 'rm -f "${seed_s1_log:-}"' EXIT
"${PSQL_BASE[@]}" -d "$V3_UPGRADE_DB" -f "scripts/pg-ci/06a-v3-authentic-seed-p1.sql" | tee "$seed_s1_log"
SEED_S1_PID="$(awk -F= '/^SEED_S1_PID=[0-9]+$/{print $2}' "$seed_s1_log" | tail -n 1)"
rm -f "$seed_s1_log"
trap - EXIT
if [[ -z "$SEED_S1_PID" || ! "$SEED_S1_PID" =~ ^[0-9]+$ ]]; then
  fail "Authentic V3 seed Session 1 did not emit a valid numeric SEED_S1_PID (got '${SEED_S1_PID}')"
fi

log "Running authentic V3 seed Session 2 (06b, fresh connection vs S1 PID ${SEED_S1_PID})..."
"${PSQL_BASE[@]}" -d "$V3_UPGRADE_DB" -v "s1_pid=${SEED_S1_PID}" -f "scripts/pg-ci/06b-v3-authentic-seed-p2.sql"

run_migration_stack "$V3_UPGRADE_DB" "Run 1 (authentic V3->V4 upgrade)"
"${PSQL_BASE[@]}" -d "$V3_UPGRADE_DB" -f "scripts/pg-ci/07-v4-authentic-post-asserts.sql"
run_migration_stack "$V3_UPGRADE_DB" "Run 2 (post-authentic-V3-upgrade idempotency)"
{
  printf "SELECT set_config('sarvex.ci_v3_upgrade_mode', 'on', false);\n"
  cat "scripts/pg-ci/02-security-and-functional-tests.sql"
} | "${PSQL_BASE[@]}" -d "$V3_UPGRADE_DB" -f -
log "PASS: Phase 2B authentic V3->V4 upgrade fixture completed cleanly on PG ${SERVER_MAJOR}."

# ----------------------------------------------------------------------------
# PHASE 3: Negative Fail-Closed Catalog & Policy Tamper Tests
# ----------------------------------------------------------------------------
log "=== PHASE 3: Negative fail-closed tamper tests (PG ${SERVER_MAJOR}) ==="
create_isolated_db "$NEGATIVE_DB"
"${PSQL_BASE[@]}" -d "$NEGATIVE_DB" -f "scripts/pg-ci/00-supabase-runtime-stub.sql"
run_migration_stack "$NEGATIVE_DB" "Baseline for negative tests"
"${PSQL_BASE[@]}" -d "$NEGATIVE_DB" -f "scripts/pg-ci/03-negative-tamper-tests.sql" >/dev/null

# N1: Unrecognized permissive policy must abort migration
"${PSQL_BASE[@]}" -d "$NEGATIVE_DB" -c 'CREATE POLICY "Allow all" ON public.orders FOR SELECT USING (true);'
expect_migration_failure "$NEGATIVE_DB" "N1 unrecognized permissive policy" "SARVEX SECURITY VIOLATION"
"${PSQL_BASE[@]}" -d "$NEGATIVE_DB" -c 'DROP POLICY "Allow all" ON public.orders;'

# N2: Tampered operation CHECK boolean-equality bypass must abort migration
"${PSQL_BASE[@]}" -d "$NEGATIVE_DB" <<'SQL'
DO $$
DECLARE
  v_con TEXT;
BEGIN
  SELECT c.conname INTO v_con
  FROM pg_catalog.pg_constraint c
  JOIN pg_catalog.pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
  WHERE c.conrelid = 'sarvex_internal.order_rpc_context'::regclass
    AND c.contype = 'c'
    AND a.attname = 'operation'
  LIMIT 1;
  EXECUTE format('ALTER TABLE sarvex_internal.order_rpc_context DROP CONSTRAINT %I', v_con);
  ALTER TABLE sarvex_internal.order_rpc_context
    ADD CONSTRAINT order_rpc_context_operation_check
    CHECK ((operation = 'place_order') = (operation = ANY (ARRAY['cancel_order_stock', 'cancel_order_item'])));
END $$;
SQL
expect_migration_failure "$NEGATIVE_DB" "N2 tampered operation CHECK bypass" "operation CHECK verification failed"
"${PSQL_BASE[@]}" -d "$NEGATIVE_DB" -c "ALTER TABLE sarvex_internal.order_rpc_context DROP CONSTRAINT order_rpc_context_operation_check;"
"${PSQL_BASE[@]}" -d "$NEGATIVE_DB" -c "ALTER TABLE sarvex_internal.order_rpc_context ADD CONSTRAINT order_rpc_context_operation_check CHECK (operation IN ('place_order', 'cancel_order_stock', 'cancel_order_item'));"

# N3: Unexpected user trigger on sarvex_internal.order_rpc_context must abort migration
"${PSQL_BASE[@]}" -d "$NEGATIVE_DB" <<'SQL'
CREATE FUNCTION sarvex_internal.ci_tamper_fn() RETURNS TRIGGER LANGUAGE plpgsql AS $$ BEGIN RETURN NEW; END; $$;
CREATE TRIGGER ci_tamper_trg BEFORE INSERT ON sarvex_internal.order_rpc_context FOR EACH ROW EXECUTE FUNCTION sarvex_internal.ci_tamper_fn();
SQL
expect_migration_failure "$NEGATIVE_DB" "N3 unexpected trigger on order_rpc_context" "unexpected trigger"
"${PSQL_BASE[@]}" -d "$NEGATIVE_DB" -c "DROP TRIGGER ci_tamper_trg ON sarvex_internal.order_rpc_context; DROP FUNCTION sarvex_internal.ci_tamper_fn();"

# N4 (cluster-global role-escalation check on authenticated) is intentionally
# deferred/excluded here so CI never mutates cluster-global PostgreSQL roles.
log "INFO: N4 cluster-global role-mutation test deferred (cluster-global role mutations disabled)."

# Confirm clean recovery after reverting tampers
run_migration_stack "$NEGATIVE_DB" "Post-tamper recovery verification"
log "PASS: Phase 3 completed cleanly on PG ${SERVER_MAJOR}."

# ----------------------------------------------------------------------------
# PHASE 4: Canonical schema file syntax verification
# ----------------------------------------------------------------------------
log "=== PHASE 4: Canonical supabase-schema.sql syntax check (PG ${SERVER_MAJOR}) ==="
create_isolated_db "$SCHEMA_DOC_DB"
"${PSQL_BASE[@]}" -d "$SCHEMA_DOC_DB" -f "scripts/pg-ci/00-supabase-runtime-stub.sql"
"${PSQL_BASE[@]}" -d "$SCHEMA_DOC_DB" -f "supabase-schema.sql"
log "PASS: Phase 4 completed cleanly on PG ${SERVER_MAJOR}."

# ----------------------------------------------------------------------------
# PHASE 5: Forward-Only V4.1..V4.1.5 Upgrade, Idempotency & Test Suite (PG15/16/17)
# Runs atop V4-migrated Fresh, Legacy, and Authentic V3->V4 isolated DBs.
# ----------------------------------------------------------------------------
run_v4_1_stack() {
  local db_name="$1"
  local label="$2"
  log "Running V4.1 + V4.1.1 + V4.1.2 + V4.1.3 + V4.1.4 + V4.1.5 migrations on ${db_name} (${label})..."
  "${PSQL_BASE[@]}" -d "$db_name" -f "supabase-production-migration-v4_1.sql"
  "${PSQL_BASE[@]}" -d "$db_name" -f "supabase-production-migration-v4_1_1.sql"
  "${PSQL_BASE[@]}" -d "$db_name" -f "20261201065641_sarvex_storage_policy_repair_v4_1_2.sql"
  "${PSQL_BASE[@]}" -d "$db_name" -f "20261201071500_sarvex_final_hardening_v4_1_3.sql"
  "${PSQL_BASE[@]}" -d "$db_name" -f "20261201073500_sarvex_storage_fail_closed_v4_1_4.sql"
  "${PSQL_BASE[@]}" -d "$db_name" -f "20261201080000_sarvex_storage_hardening_v4_1_5.sql"
}

CONC_DIR=""
cleanup_phase5_state() {
  set +e
  for db_restore in "${FRESH_DB}" "${LEGACY_DB}" "${V3_UPGRADE_DB}" "${ZERO_ADMIN_DB}"; do
    if [ -n "$db_restore" ]; then
      "${PSQL_BASE[@]}" -d "$db_restore" -c "UPDATE sarvex_internal.marketplace_runtime_controls SET marketplace_writes_enabled = FALSE, updated_reason = 'CI trap restored fail-closed write freeze' WHERE id = 1;" >/dev/null 2>&1 || true
    fi
  done
  if [ -n "${CONC_DIR:-}" ] && [ -d "$CONC_DIR" ]; then
    rm -rf "$CONC_DIR" >/dev/null 2>&1 || true
  fi
}
trap cleanup_phase5_state EXIT

run_synchronized_concurrency_case() {
  local case_id="$1"
  local case_title="$2"
  local sql_a_hold="$3"
  local sql_b_conflict="$4"

  local fifo_a="${CONC_DIR}/fifo_a_${case_id}"
  local fifo_b="${CONC_DIR}/fifo_b_${case_id}"
  local log_a="${CONC_DIR}/log_a_${case_id}.log"
  local log_b="${CONC_DIR}/log_b_${case_id}.log"
  local app_a="sarvex_conc_a_${case_id}"
  local app_b="sarvex_conc_b_${case_id}"

  mkfifo "$fifo_a" "$fifo_b"
  : >"$log_a"
  : >"$log_b"

  exec 3<>"$fifo_a"
  exec 4<>"$fifo_b"

  PGAPPNAME="$app_a" "${PSQL_BASE[@]}" -d "$FRESH_DB" <&3 >"$log_a" 2>&1 &
  local pid_a=$!

  PGAPPNAME="$app_b" "${PSQL_BASE[@]}" -d "$FRESH_DB" <&4 >"$log_b" 2>&1 &
  local pid_b=$!

  # 1. Start Session A and acquire lock up to barrier marker
  printf "%s\nSELECT 1 AS s1_barrier_lock_held;\n" "$sql_a_hold" >&3

  local waited=0
  local held=0
  while [ "$waited" -lt 100 ]; do
    if ! kill -0 "$pid_a" 2>/dev/null; then
      break
    fi
    if grep -q "s1_barrier_lock_held" "$log_a"; then
      held=1
      break
    fi
    sleep 0.05
    waited=$((waited + 1))
  done

  if [ "$held" -ne 1 ]; then
    printf "\\q\n" >&3 || true
    printf "\\q\n" >&4 || true
    exec 3>&- 4>&-
    wait "$pid_a" 2>/dev/null || true
    wait "$pid_b" 2>/dev/null || true
    cat "$log_a" >&2 || true
    fail "Concurrency case '${case_title}' failed before Session A reached lock barrier."
  fi

  # 2. Launch Session B conflicting operation (should block on Session A's lock)
  printf "%s\nCOMMIT;\n\\q\n" "$sql_b_conflict" >&4

  local observed_lock=0
  waited=0
  while [ "$waited" -lt 60 ]; do
    if ! kill -0 "$pid_b" 2>/dev/null; then
      break
    fi
    local wait_state
    wait_state="$("${PSQL_BASE[@]}" -d "$FRESH_DB" -tAc "SELECT COALESCE(wait_event_type, '') FROM pg_stat_activity WHERE datname = '${FRESH_DB}' AND application_name = '${app_b}' LIMIT 1;" 2>/dev/null || true)"
    if [ "$wait_state" = "Lock" ]; then
      observed_lock=1
      break
    fi
    sleep 0.05
    waited=$((waited + 1))
  done

  # 3. Release Session A commit so Session B proceeds
  printf "COMMIT;\n\\q\n" >&3

  set +e
  wait "$pid_a"; local rc_a=$?
  wait "$pid_b"; local rc_b=$?
  set -e

  exec 3>&- 4>&-
  rm -f "$fifo_a" "$fifo_b"

  if [ "$observed_lock" -ne 1 ]; then
    cat "$log_a" >&2 || true
    cat "$log_b" >&2 || true
    fail "Concurrency case '${case_title}' did not observe genuine Lock wait overlap between Session A and Session B."
  fi

  if [ "$rc_a" -ne 0 ] || [ "$rc_b" -ne 0 ] || grep -qE "40P01|deadlock detected|lock timeout|ERROR:" "$log_a" "$log_b"; then
    cat "$log_a" >&2 || true
    cat "$log_b" >&2 || true
    fail "Concurrency case '${case_title}' failed (rc_a=${rc_a}, rc_b=${rc_b})"
  fi

  log "PASS (lock overlap verified, 0 deadlocks): ${case_title}"
}

log "=== PHASE 5: V4.1..V4.1.5 upgrade, idempotency, security & concurrency tests (PG ${SERVER_MAJOR}) ==="

for target_pair in "${FRESH_DB}:fresh+V4" "${LEGACY_DB}:legacy+V4" "${V3_UPGRADE_DB}:authentic-V3+V4"; do
  target_db="${target_pair%%:*}"
  target_lbl="${target_pair#*:}"

  run_v4_1_stack "$target_db" "Run 1 (${target_lbl} -> V4.1.5)"
  run_v4_1_stack "$target_db" "Run 2 (idempotency ${target_lbl} -> V4.1.5)"
  "${PSQL_BASE[@]}" -d "$target_db" -f "scripts/pg-ci/08-v4_1-security-functional-tests.sql"
  "${PSQL_BASE[@]}" -d "$target_db" -f "scripts/pg-ci/09-v4_1-concurrency-lock-tests.sql"
  "${PSQL_BASE[@]}" -d "$target_db" -f "scripts/pg-ci/10-v4_1-post-asserts.sql"
done

# Deterministic multi-session synchronized barrier concurrency tests on FRESH_DB
CONC_DIR="$(mktemp -d)"
log "Seeding isolated concurrency test fixtures on ${FRESH_DB}..."

"${PSQL_BASE[@]}" -d "$FRESH_DB" <<'SQL'
BEGIN;

INSERT INTO sarvex_internal.maintenance_context (txid, backend_pid, operation, target_table, target_id)
VALUES (txid_current(), pg_backend_pid(), 'v4_1_migration_backfill', NULL, NULL);

INSERT INTO auth.users (id, email, email_confirmed_at, raw_user_meta_data)
VALUES
  ('b4100000-0000-4000-8000-000000000011', 'conc-buyer1@example.test', NOW(), '{"full_name":"Conc Buyer One"}'::jsonb),
  ('b4100000-0000-4000-8000-000000000012', 'conc-buyer2@example.test', NOW(), '{"full_name":"Conc Buyer Two"}'::jsonb),
  ('b4100000-0000-4000-8000-000000000013', 'conc-seller1@example.test', NOW(), '{"full_name":"Conc Seller One"}'::jsonb),
  ('b4100000-0000-4000-8000-000000000014', 'conc-seller2@example.test', NOW(), '{"full_name":"Conc Seller Two"}'::jsonb)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.customer_profiles (owner_id, email, display_name, account_role)
VALUES
  ('b4100000-0000-4000-8000-000000000011', 'conc-buyer1@example.test',  'Conc Buyer One',  'customer'),
  ('b4100000-0000-4000-8000-000000000012', 'conc-buyer2@example.test',  'Conc Buyer Two',  'customer'),
  ('b4100000-0000-4000-8000-000000000013', 'conc-seller1@example.test', 'Conc Seller One', 'seller'),
  ('b4100000-0000-4000-8000-000000000014', 'conc-seller2@example.test', 'Conc Seller Two', 'seller')
ON CONFLICT (owner_id) DO UPDATE SET account_role = EXCLUDED.account_role;

INSERT INTO public.seller_shops (id, owner_id, shop_name, owner_name, phone, city, state, pincode, approval_status, commission_rate, is_archived)
VALUES
  ('b4100000-0000-4000-8000-000000000111', 'b4100000-0000-4000-8000-000000000013', 'Conc Shop One', 'Conc Seller One', '9876543311', 'Pune', 'Maharashtra', '411001', 'approved', 10.0, FALSE),
  ('b4100000-0000-4000-8000-000000000112', 'b4100000-0000-4000-8000-000000000014', 'Conc Shop Two', 'Conc Seller Two', '9876543312', 'Jaipur', 'Rajasthan', '302001', 'approved', 10.0, FALSE)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.products (id, seller_shop_id, category, product_name, price_inr, mrp, stock_quantity, is_archived, archived_by_admin)
VALUES
  ('b4100000-0000-4000-8000-000000000211', 'b4100000-0000-4000-8000-000000000111', 'v41-electronics', 'Conc Product One', 500.00, 700.00, 25, FALSE, FALSE),
  ('b4100000-0000-4000-8000-000000000212', 'b4100000-0000-4000-8000-000000000112', 'v41-electronics', 'Conc Product Two', 800.00, 1000.00, 25, FALSE, FALSE)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.orders (
  id, order_code, customer_id, customer_name, customer_phone,
  shipping_address, city, state, pincode,
  total_amount, active_total_amount, cancelled_amount, financial_reconciliation_status,
  payment_method, status
) VALUES (
  'b4100000-0000-4000-8000-000000000311', 'SRX-CONC-DELIV-1', 'b4100000-0000-4000-8000-000000000011',
  'Conc Buyer One', '9876543210', '10 MG Road', 'Bengaluru', 'Karnataka', '560001',
  500.00, 500.00, 0.00, 'reconciled', 'cod', 'delivered'
) ON CONFLICT (id) DO NOTHING;

INSERT INTO public.order_items (
  id, order_id, product_id, seller_shop_id, product_name, price_inr, quantity,
  commission_rate, commission_amount, seller_payable_amount, item_status
) VALUES (
  'b4100000-0000-4000-8000-000000000411', 'b4100000-0000-4000-8000-000000000311',
  'b4100000-0000-4000-8000-000000000211', 'b4100000-0000-4000-8000-000000000111',
  'Conc Product One', 500.00, 1, 10.0, 50.00, 450.00, 'delivered'
) ON CONFLICT (id) DO NOTHING;

DELETE FROM sarvex_internal.maintenance_context
WHERE txid = txid_current() AND backend_pid = pg_backend_pid() AND operation = 'v4_1_migration_backfill';

COMMIT;

UPDATE sarvex_internal.marketplace_runtime_controls
SET marketplace_writes_enabled = TRUE, updated_reason = 'CI V4.1.1 synchronized concurrency tests'
WHERE id = 1;
SQL

# Place multi-seller order for Case 2 and capture its item UUIDs
MULTI_ITEMS="$("${PSQL_BASE[@]}" -d "$FRESH_DB" -tAc "
DO \$\$
DECLARE
  v_res JSONB;
  v_oid UUID;
  v_i1 UUID;
  v_i2 UUID;
BEGIN
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', 'b4100000-0000-4000-8000-000000000011', true);
  v_res := public.place_sarvex_order(
    'Conc Buyer One', '9876543210', 'conc-buyer1@example.test',
    '10 MG Road', 'Bengaluru', 'Karnataka', '560001',
    jsonb_build_array(
      jsonb_build_object('product_id', 'b4100000-0000-4000-8000-000000000211', 'quantity', 1),
      jsonb_build_object('product_id', 'b4100000-0000-4000-8000-000000000212', 'quantity', 1)
    ),
    'v411-conc-order2'
  );
  v_oid := (v_res ->> 'order_id')::uuid;
  PERFORM set_config('sarvex.conc_order2_id', v_oid::text, true);
END \$\$;
SELECT
  (SELECT id FROM public.order_items WHERE order_id = o.id AND product_id = 'b4100000-0000-4000-8000-000000000211') || '|' ||
  (SELECT id FROM public.order_items WHERE order_id = o.id AND product_id = 'b4100000-0000-4000-8000-000000000212')
FROM public.order_idempotency_keys k
JOIN public.orders o ON o.id = k.order_id
WHERE k.customer_id = 'b4100000-0000-4000-8000-000000000011' AND k.idempotency_key = 'v411-conc-order2';
")"

CONC_ITEM1="${MULTI_ITEMS%%|*}"
CONC_ITEM2="${MULTI_ITEMS#*|}"
UUID_RE='^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
if [[ -z "$CONC_ITEM1" || -z "$CONC_ITEM2" || ! "$CONC_ITEM1" =~ $UUID_RE || ! "$CONC_ITEM2" =~ $UUID_RE || "$CONC_ITEM1" == "$CONC_ITEM2" ]]; then
  fail "Failed to prepare valid multi-seller concurrency order item UUIDs (got '${MULTI_ITEMS}')"
fi

# Case 1: Concurrent checkout vs seller product price update on same product
run_synchronized_concurrency_case "case1" "Checkout vs Seller Product Update" \
"SET lock_timeout = '5s';
SET statement_timeout = '10s';
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.role', 'authenticated', true);
SELECT set_config('request.jwt.claim.sub', 'b4100000-0000-4000-8000-000000000012', true);
SELECT public.place_sarvex_order(
  'Conc Buyer Two', '9876543210', 'conc-buyer2@example.test',
  '12 MG Road', 'Bengaluru', 'Karnataka', '560001',
  jsonb_build_array(jsonb_build_object('product_id', 'b4100000-0000-4000-8000-000000000211', 'quantity', 2)),
  'v411-conc-case1'
);" \
"SET lock_timeout = '5s';
SET statement_timeout = '10s';
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.role', 'authenticated', true);
SELECT set_config('request.jwt.claim.sub', 'b4100000-0000-4000-8000-000000000013', true);
UPDATE public.products SET price_inr = 550.00 WHERE id = 'b4100000-0000-4000-8000-000000000211';"

# Case 2: Item cancellation vs fulfillment status update on overlapping multi-item order
run_synchronized_concurrency_case "case2" "Item Cancellation vs Fulfillment Status Update" \
"SET lock_timeout = '5s';
SET statement_timeout = '10s';
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.role', 'authenticated', true);
SELECT set_config('request.jwt.claim.sub', 'b4100000-0000-4000-8000-000000000011', true);
SELECT public.cancel_sarvex_order_item('${CONC_ITEM1}');" \
"SET lock_timeout = '5s';
SET statement_timeout = '10s';
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.role', 'authenticated', true);
SELECT set_config('request.jwt.claim.sub', 'b4100000-0000-4000-8000-000000000014', true);
SELECT public.update_sarvex_order_items_status(ARRAY['${CONC_ITEM2}'::uuid], 'confirmed');"

# Case 3: Review insertion (trg_05_lock_product_for_review) vs concurrent checkout on same product
run_synchronized_concurrency_case "case3" "Review Insertion vs Concurrent Checkout" \
"SET lock_timeout = '5s';
SET statement_timeout = '10s';
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.role', 'authenticated', true);
SELECT set_config('request.jwt.claim.sub', 'b4100000-0000-4000-8000-000000000011', true);
INSERT INTO public.reviews (id, product_id, customer_id, customer_name, rating, title, comment)
VALUES (gen_random_uuid(), 'b4100000-0000-4000-8000-000000000211', 'b4100000-0000-4000-8000-000000000011', 'Conc Buyer One', 5, 'Verified Review', 'Concurrent safe check');" \
"SET lock_timeout = '5s';
SET statement_timeout = '10s';
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.role', 'authenticated', true);
SELECT set_config('request.jwt.claim.sub', 'b4100000-0000-4000-8000-000000000012', true);
SELECT public.place_sarvex_order(
  'Conc Buyer Two', '9876543210', 'conc-buyer2@example.test',
  '12 MG Road', 'Bengaluru', 'Karnataka', '560001',
  jsonb_build_array(jsonb_build_object('product_id', 'b4100000-0000-4000-8000-000000000211', 'quantity', 1)),
  'v411-conc-case3'
);"

# Assert post-concurrency financial, stock, rating & context invariants
"${PSQL_BASE[@]}" -d "$FRESH_DB" -v "item1=${CONC_ITEM1}" -v "item2=${CONC_ITEM2}" <<'SQL'
BEGIN;

SELECT set_config('sarvex.conc_item1', :'item1', true);
SELECT set_config('sarvex.conc_item2', :'item2', true);

DO $conc_assert$
DECLARE
  v_item1_id UUID;
  v_item2_id UUID;
  v_stock INTEGER;
  v_price NUMERIC(12,2);
  v_rating_cnt INTEGER;
  v_st1 TEXT;
  v_st2 TEXT;
  v_tot NUMERIC(12,2);
  v_act NUMERIC(12,2);
  v_can NUMERIC(12,2);
BEGIN
  v_item1_id := NULLIF(trim(COALESCE(current_setting('sarvex.conc_item1', true), '')), '')::uuid;
  v_item2_id := NULLIF(trim(COALESCE(current_setting('sarvex.conc_item2', true), '')), '')::uuid;
  IF v_item1_id IS NULL OR v_item2_id IS NULL OR v_item1_id = v_item2_id THEN
    RAISE EXCEPTION 'CONCURRENCY INVARIANT FAIL: Missing or invalid item UUIDs (item1=%, item2=%)', v_item1_id, v_item2_id;
  END IF;

  SELECT stock_quantity, price_inr, rating_count INTO v_stock, v_price, v_rating_cnt
  FROM public.products WHERE id = 'b4100000-0000-4000-8000-000000000211';

  -- Initial 25 - 1 (order2) - 2 (case1) + 1 (case2 cancel) - 1 (case3) = 22
  IF v_stock <> 22 OR v_price <> 550.00 OR v_rating_cnt <> 1 THEN
    RAISE EXCEPTION 'CONCURRENCY INVARIANT FAIL: prod1 stock=%, price=%, rating_count=%', v_stock, v_price, v_rating_cnt;
  END IF;

  SELECT oi.item_status INTO v_st1 FROM public.order_items oi WHERE oi.id = v_item1_id;
  SELECT oi.item_status INTO v_st2 FROM public.order_items oi WHERE oi.id = v_item2_id;
  IF v_st1 IS DISTINCT FROM 'cancelled' OR v_st2 IS DISTINCT FROM 'confirmed' THEN
    RAISE EXCEPTION 'CONCURRENCY INVARIANT FAIL: overlapping items status item1=%, item2=%', v_st1, v_st2;
  END IF;

  SELECT o.total_amount, o.active_total_amount, o.cancelled_amount
  INTO v_tot, v_act, v_can
  FROM public.order_items oi
  JOIN public.orders o ON o.id = oi.order_id
  WHERE oi.id = v_item1_id;
  IF v_tot <> 1300.00 OR v_act <> 800.00 OR v_can <> 500.00 THEN
    RAISE EXCEPTION 'CONCURRENCY INVARIANT FAIL: Option A totals mismatch total=%, active=%, cancelled=%', v_tot, v_act, v_can;
  END IF;
END $conc_assert$;

COMMIT;
SQL

"${PSQL_BASE[@]}" -d "$FRESH_DB" -c "UPDATE sarvex_internal.marketplace_runtime_controls SET marketplace_writes_enabled = FALSE, updated_reason = 'Restored fail-closed write freeze after concurrency suite' WHERE id = 1;" >/dev/null
"${PSQL_BASE[@]}" -d "$FRESH_DB" -f "scripts/pg-ci/09-v4_1-concurrency-lock-tests.sql"
"${PSQL_BASE[@]}" -d "$FRESH_DB" -f "scripts/pg-ci/10-v4_1-post-asserts.sql"

log "PASS: Phase 5 V4.1..V4.1.5 suite completed cleanly on PG ${SERVER_MAJOR}."

# ----------------------------------------------------------------------------
# PHASE 5B: Isolated Storage Negative-Condition & Atomicity Simulations (PG15/16/17)
# ----------------------------------------------------------------------------
log "=== PHASE 5B: Storage repair negative-condition simulations (PG ${SERVER_MAJOR}) ==="
create_isolated_db "$STORAGE_NEG_DB"
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f "scripts/pg-ci/00-supabase-runtime-stub.sql"
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f "supabase-production-migration.sql"

# S1: V4.1.2 executed before V4.1.1 helper exists must emit MISSING_STORAGE_HELPER and install 0 RESTRICTIVE policies
s1_log="$(mktemp)"
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f "20261201065641_sarvex_storage_policy_repair_v4_1_2.sql" >"$s1_log" 2>&1
if ! grep -q "MISSING_STORAGE_HELPER" "$s1_log"; then
  cat "$s1_log" >&2
  rm -f "$s1_log"
  fail "Phase 5B S1 did not emit MISSING_STORAGE_HELPER warning when helper is absent."
fi
rm -f "$s1_log"

s1_cnt="$("${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -tAc "SELECT count(*) FROM pg_catalog.pg_policies WHERE schemaname = 'storage' AND tablename = 'objects' AND permissive = 'RESTRICTIVE' AND policyname LIKE 'SARVEX write freeze and active shop guard%';")"
if [ "$s1_cnt" -ne 0 ]; then
  fail "Phase 5B S1 unexpectedly installed ${s1_cnt} RESTRICTIVE storage policies without helper."
fi
log "PASS (S1): MISSING_STORAGE_HELPER verified with 0 policies installed."

# Apply V4.1 + V4.1.1 before S2/S3
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f "supabase-production-migration-v4_1.sql"
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f "supabase-production-migration-v4_1_1.sql"

# S2: Disabled RLS on storage.objects must emit CRITICAL_STORAGE_RLS_DISABLED
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -c "ALTER TABLE storage.objects DISABLE ROW LEVEL SECURITY;"
s2_log="$(mktemp)"
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f "20261201065641_sarvex_storage_policy_repair_v4_1_2.sql" >"$s2_log" 2>&1
if ! grep -q "CRITICAL_STORAGE_RLS_DISABLED" "$s2_log"; then
  cat "$s2_log" >&2
  rm -f "$s2_log"
  fail "Phase 5B S2 did not emit CRITICAL_STORAGE_RLS_DISABLED warning when relrowsecurity=FALSE."
fi
rm -f "$s2_log"
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -c "ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;"
log "PASS (S2): CRITICAL_STORAGE_RLS_DISABLED warning verified."

# S3: Non-owner 42501 insufficient_privilege sub-block atomicity (0 partial RESTRICTIVE policies, 10 PERMISSIVE preserved)
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" <<'SQL'
DROP POLICY IF EXISTS "SARVEX write freeze and active shop guard (INSERT)" ON storage.objects;
DROP POLICY IF EXISTS "SARVEX write freeze and active shop guard (UPDATE)" ON storage.objects;
DROP POLICY IF EXISTS "SARVEX write freeze and active shop guard (DELETE)" ON storage.objects;
SQL

s3_log="$(mktemp)"
{
  printf "SET ROLE authenticated;\n"
  cat "20261201065641_sarvex_storage_policy_repair_v4_1_2.sql"
  printf "\nRESET ROLE;\n"
} | "${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f - >"$s3_log" 2>&1

if ! grep -q "SKIPPED_STORAGE_FREEZE_POLICY" "$s3_log"; then
  cat "$s3_log" >&2
  rm -f "$s3_log"
  fail "Phase 5B S3 did not emit SKIPPED_STORAGE_FREEZE_POLICY under non-owner 42501 failure."
fi
rm -f "$s3_log"

s3_rest_cnt="$("${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -tAc "SELECT count(*) FROM pg_catalog.pg_policies WHERE schemaname = 'storage' AND tablename = 'objects' AND permissive = 'RESTRICTIVE' AND policyname LIKE 'SARVEX write freeze and active shop guard%';")"
s3_perm_cnt="$("${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -tAc "SELECT count(*) FROM pg_catalog.pg_policies WHERE schemaname = 'storage' AND tablename = 'objects' AND permissive = 'PERMISSIVE';")"
if [ "$s3_rest_cnt" -ne 0 ] || [ "$s3_perm_cnt" -ne 10 ]; then
  fail "Phase 5B S3 atomicity check failed (restrictive=${s3_rest_cnt}, permissive=${s3_perm_cnt})."
fi
log "PASS (S3): 42501 insufficient_privilege rolled back atomically with 0 partial policies and 10 V4 permissive policies intact."

# Apply V4.1.3 hardened helper before V4.1.4 fail-closed negative tests
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f "20261201071500_sarvex_final_hardening_v4_1_3.sql"

# S4: Disabled RLS on storage.objects must cause V4.1.4 to FAIL CLOSED (non-zero + CRITICAL_STORAGE_RLS_DISABLED)
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -c "ALTER TABLE storage.objects DISABLE ROW LEVEL SECURITY;"
s4_log="$(mktemp)"
set +e
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f "20261201073500_sarvex_storage_fail_closed_v4_1_4.sql" >"$s4_log" 2>&1
s4_rc=$?
set -e
if [ "$s4_rc" -eq 0 ] || ! grep -q "CRITICAL_STORAGE_RLS_DISABLED" "$s4_log"; then
  cat "$s4_log" >&2
  rm -f "$s4_log"
  fail "Phase 5B S4 failed: V4.1.4 did not fail closed on relrowsecurity=FALSE (rc=${s4_rc})."
fi
rm -f "$s4_log"
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -c "ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;"
log "PASS (S4): V4.1.4 failed closed on relrowsecurity=FALSE."

# S5: Non-owner 42501 insufficient_privilege when 3 RESTRICTIVE policies are absent must cause V4.1.4 to FAIL CLOSED
s5_log="$(mktemp)"
set +e
{
  printf "SET ROLE authenticated;\n"
  cat "20261201073500_sarvex_storage_fail_closed_v4_1_4.sql"
  printf "\nRESET ROLE;\n"
} | "${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f - >"$s5_log" 2>&1
s5_rc=$?
set -e
if [ "$s5_rc" -eq 0 ] || ! grep -q "STORAGE_FREEZE_POLICY_INSTALL_FAILED" "$s5_log"; then
  cat "$s5_log" >&2
  rm -f "$s5_log"
  fail "Phase 5B S5 failed: V4.1.4 did not fail closed on 42501 insufficient_privilege (rc=${s5_rc})."
fi
rm -f "$s5_log"

s5_rest_cnt="$("${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -tAc "SELECT count(*) FROM pg_catalog.pg_policies WHERE schemaname = 'storage' AND tablename = 'objects' AND permissive = 'RESTRICTIVE' AND policyname LIKE 'SARVEX write freeze and active shop guard%';")"
s5_perm_cnt="$("${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -tAc "SELECT count(*) FROM pg_catalog.pg_policies WHERE schemaname = 'storage' AND tablename = 'objects' AND permissive = 'PERMISSIVE';")"
if [ "$s5_rest_cnt" -ne 0 ] || [ "$s5_perm_cnt" -ne 10 ]; then
  fail "Phase 5B S5 atomicity check failed (restrictive=${s5_rest_cnt}, permissive=${s5_perm_cnt})."
fi
log "PASS (S5): V4.1.4 failed closed on 42501 with 0 partial restrictive policies and 10 V4 permissive policies intact."

# S6: Tampered policy expression ("TRUE OR can_write_marketplace_storage_object(bucket_id)") must NOT pass V4.1.5
#     Even when 3 policies exist with the substring match, V4.1.5 rejects the tampered expression: non-owner fails closed (42501),
#     and authorized owner replaces it atomically before passing strict post-asserts.
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f "20261201065641_sarvex_storage_policy_repair_v4_1_2.sql"
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" <<'SQL'
DROP POLICY IF EXISTS "SARVEX write freeze and active shop guard (INSERT)" ON storage.objects;
CREATE POLICY "SARVEX write freeze and active shop guard (INSERT)"
  ON storage.objects
  AS RESTRICTIVE
  FOR INSERT
  TO authenticated
  WITH CHECK (TRUE OR public.can_write_marketplace_storage_object(bucket_id));
SQL

s6_log="$(mktemp)"
set +e
{
  printf "SET ROLE authenticated;\n"
  cat "20261201080000_sarvex_storage_hardening_v4_1_5.sql"
  printf "\nRESET ROLE;\n"
} | "${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f - >"$s6_log" 2>&1
s6_rc=$?
set -e
if [ "$s6_rc" -eq 0 ] || ! grep -q "STORAGE_FREEZE_POLICY_INSTALL_FAILED" "$s6_log"; then
  cat "$s6_log" >&2
  rm -f "$s6_log"
  fail "Phase 5B S6 failed: V4.1.5 accepted tampered TRUE OR storage expression under non-owner (rc=${s6_rc})."
fi
rm -f "$s6_log"
log "PASS (S6): V4.1.5 rejected tampered TRUE OR storage expression and failed closed under non-owner 42501."

# S6 direct owner remediation: verify tampered TRUE OR policy is still present, then run V4.1.5 DIRECTLY
# as table owner WITHOUT running V4.1.2 first, so V4.1.5's own v_valid_policy_count <> 3 repair branch executes.
s6_pre_tamper_cnt="$("${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -tAc "SELECT count(*) FROM pg_catalog.pg_policies WHERE schemaname = 'storage' AND tablename = 'objects' AND policyname = 'SARVEX write freeze and active shop guard (INSERT)' AND COALESCE(with_check, '') ~* '\mtrue\M';")"
if [ "$s6_pre_tamper_cnt" -ne 1 ]; then
  fail "Phase 5B S6 pre-remediation check failed: expected tampered TRUE OR policy to still exist before direct V4.1.5 run (found=${s6_pre_tamper_cnt})."
fi

s6_rec_log="$(mktemp)"
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f "20261201080000_sarvex_storage_hardening_v4_1_5.sql" >"$s6_rec_log" 2>&1
if ! grep -q "VERIFIED_STORAGE_FREEZE_STRICT_FAIL_CLOSED" "$s6_rec_log"; then
  cat "$s6_rec_log" >&2
  rm -f "$s6_rec_log"
  fail "Phase 5B S6 direct V4.1.5 owner remediation did not emit VERIFIED_STORAGE_FREEZE_STRICT_FAIL_CLOSED."
fi
rm -f "$s6_rec_log"
log "PASS (S6): Direct owner execution of V4.1.5 detected and remediated tampered TRUE OR policy without V4.1.2 pre-repair."

# Narrowly scoped S6 post-recovery assertion (same authoritative catalog invariants as 10-v4_1-post-asserts.sql Section 8)
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" <<'SQL'
DO $s6_post_recover$
DECLARE
  v_writes_enabled BOOLEAN;
  v_tamper_cnt     INTEGER;
  v_valid_cnt      INTEGER;
  v_perm_cnt       INTEGER;
BEGIN
  SELECT marketplace_writes_enabled INTO v_writes_enabled
  FROM sarvex_internal.marketplace_runtime_controls WHERE id = 1;
  IF v_writes_enabled IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'S6 POST-ASSERT FAIL: marketplace_writes_enabled expected FALSE, got %', v_writes_enabled;
  END IF;

  SELECT count(*) INTO v_tamper_cnt
  FROM pg_catalog.pg_policies p
  WHERE p.schemaname = 'storage'
    AND p.tablename = 'objects'
    AND p.permissive = 'RESTRICTIVE'
    AND (COALESCE(p.qual, '') ~* '\mtrue\M' OR COALESCE(p.with_check, '') ~* '\mtrue\M');
  IF v_tamper_cnt <> 0 THEN
    RAISE EXCEPTION 'S6 POST-ASSERT FAIL: Tampered TRUE expression still present in % RESTRICTIVE storage policy(ies)', v_tamper_cnt;
  END IF;

  SELECT count(*) INTO v_valid_cnt
  FROM pg_catalog.pg_policies p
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
    );
  IF v_valid_cnt <> 3 THEN
    RAISE EXCEPTION 'S6 POST-ASSERT FAIL: Expected 3 exact AS RESTRICTIVE SARVEX policies after direct V4.1.5 recovery, got %', v_valid_cnt;
  END IF;

  SELECT count(*) INTO v_perm_cnt
  FROM pg_catalog.pg_policies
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
    );
  IF v_perm_cnt <> 10 THEN
    RAISE EXCEPTION 'S6 POST-ASSERT FAIL: Expected 10 V4 PERMISSIVE policies intact after direct V4.1.5 recovery, got %', v_perm_cnt;
  END IF;

  IF public.can_write_marketplace_storage_object('product-images') IS DISTINCT FROM FALSE
     OR public.can_write_marketplace_storage_object('seller-kyc-documents') IS DISTINCT FROM FALSE
     OR public.can_write_marketplace_storage_object('unknown-bucket') IS DISTINCT FROM FALSE
     OR public.can_write_marketplace_storage_object(NULL) IS DISTINCT FROM FALSE THEN
    RAISE EXCEPTION 'S6 POST-ASSERT FAIL: Storage write-freeze helper did not fail closed';
  END IF;
END $s6_post_recover$;
SQL
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f "scripts/pg-ci/10-v4_1-post-asserts.sql"

# Final full-stack idempotency cleanup (only AFTER direct V4.1.5 recovery & post-asserts passed)
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f "20261201065641_sarvex_storage_policy_repair_v4_1_2.sql"
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f "20261201071500_sarvex_final_hardening_v4_1_3.sql"
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f "20261201073500_sarvex_storage_fail_closed_v4_1_4.sql"
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f "20261201080000_sarvex_storage_hardening_v4_1_5.sql"
"${PSQL_BASE[@]}" -d "$STORAGE_NEG_DB" -f "scripts/pg-ci/10-v4_1-post-asserts.sql"
log "PASS: Phase 5B storage negative-condition simulations & recovery verified cleanly on PG ${SERVER_MAJOR}."

# ----------------------------------------------------------------------------
# PHASE 5C: Zero-Admin Initial Bootstrap & Privilege Boundary Fixture (F-05)
# Executes strictly against an isolated fresh V4+V4.1..V4.1.5 DB with zero
# seed admins, ensuring bootstrap_first_admin_for_user ACLs and zero-admin
# fail-closed behavior remain verified inside PostgreSQL CI.
# ----------------------------------------------------------------------------
log "=== PHASE 5C: Zero-admin initial bootstrap security fixture (PG ${SERVER_MAJOR}) ==="
create_isolated_db "$ZERO_ADMIN_DB"
"${PSQL_BASE[@]}" -d "$ZERO_ADMIN_DB" -f "scripts/pg-ci/00-supabase-runtime-stub.sql"
run_migration_stack "$ZERO_ADMIN_DB" "Phase 5C zero-admin baseline (V4)"
run_v4_1_stack "$ZERO_ADMIN_DB" "Phase 5C zero-admin baseline (V4.1..V4.1.5)"
"${PSQL_BASE[@]}" -d "$ZERO_ADMIN_DB" -f "scripts/pg-ci/11-v4_1-bootstrap-zero-admin-test.sql"
"${PSQL_BASE[@]}" -d "$ZERO_ADMIN_DB" -f "scripts/pg-ci/10-v4_1-post-asserts.sql"
log "PASS: Phase 5C zero-admin bootstrap fixture & post-asserts verified cleanly on PG ${SERVER_MAJOR}."
log "ALL POSTGRESQL ${SERVER_MAJOR} CI CHECKS PASSED."
