#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

REPAIR_SQL="20261201065641_sarvex_storage_policy_repair_v4_1_2.sql"
HARDENING_SQL="20261201071500_sarvex_final_hardening_v4_1_3.sql"
V414_SQL="20261201073500_sarvex_storage_fail_closed_v4_1_4.sql"
V415_SQL="20261201080000_sarvex_storage_hardening_v4_1_5.sql"
FUNC_TEST_SQL="scripts/pg-ci/08-v4_1-security-functional-tests.sql"
RUNNER_SH="scripts/pg-ci/run-postgres-tests.sh"
WORKFLOW_YML=".github/workflows/postgres-runtime.yml"

pass() {
  printf '[static-check] PASS: %s\n' "$*"
}

fail() {
  printf '::error::[static-check] FAIL: %s\n' "$*" >&2
  exit 1
}

compute_sha256() {
  local target_file="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$target_file" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$target_file" | awk '{print $1}'
  else
    fail "Neither sha256sum nor shasum is available."
  fi
}

[ -f "$REPAIR_SQL" ] || fail "Missing repair migration: $REPAIR_SQL"
[ -f "$HARDENING_SQL" ] || fail "Missing final hardening migration: $HARDENING_SQL"
[ -f "$V414_SQL" ] || fail "Missing fail-closed storage migration: $V414_SQL"
[ -f "$V415_SQL" ] || fail "Missing strict storage hardening migration: $V415_SQL"
[ -f "$FUNC_TEST_SQL" ] || fail "Missing V4.1 functional test suite: $FUNC_TEST_SQL"
[ -f "$RUNNER_SH" ] || fail "Missing CI runner: $RUNNER_SH"
[ -f "$WORKFLOW_YML" ] || fail "Missing workflow file: $WORKFLOW_YML"

# ----------------------------------------------------------------------------
# 1. Immutable baseline SHA-256 verification
# ----------------------------------------------------------------------------
verify_immutable() {
  local path="$1"
  local expected="$2"
  [ -f "$path" ] || fail "Immutable baseline file missing: $path"
  local actual
  actual="$(compute_sha256 "$path")"
  if [ "$actual" != "$expected" ]; then
    fail "Immutable baseline hash changed for $path (expected $expected, got $actual)"
  fi
}

verify_immutable "supabase-production-migration.sql" "6d1ec4ee59833a0fde0e18f3354de88245cdf76e7a2c2bdfc61856e9fe4e2df1"
verify_immutable "supabase-production-migration-v4_1.sql" "a3119122d1cc6b47e74621fd9095db3b61145d3ca6cceccf9af224e38dcbff03"
verify_immutable "supabase-production-migration-v4_1_1.sql" "152094c0c30e8f09e02021b74195f8c503306848dd903b8e1656877180d56202"
verify_immutable "20261201065641_sarvex_storage_policy_repair_v4_1_2.sql" "0644189ec35cd7e53ebb7bcf94f499ed273f7f92741836844f753d6dcd270774"
# Accepted post-Step-15A-47 baselines (not original Git history; .git is absent in this workspace):
verify_immutable "20261201071500_sarvex_final_hardening_v4_1_3.sql" "8684d2276560ee0fb3453f9dfeade7db5cf5538e083dc41aa29d89a659d7b798"
verify_immutable "20261201073500_sarvex_storage_fail_closed_v4_1_4.sql" "97374619fe2bb9ab50384aab25e68956a3cf62b95952176f5e305965a5d3c0a9"
verify_immutable "scripts/pg-ci/v3-authentic/01_supabase-production-migration.sql" "9c96e4d6d2c25e50af73b5eb39f90d1e005e6978d09c89e92e29f3d5844ca148"
verify_immutable "scripts/pg-ci/v3-authentic/02_supabase-production-security-followup.sql" "e2b6411cf495be832954f812f2dfa786f81d9027c53e269e42e0f71066f19a12"
verify_immutable "scripts/pg-ci/v3-authentic/03_20261120090000_sarvex_security_remediation_v3.sql" "c8ddfcff1b2a349c5e1573388c596a300594ef6abee4c17711344b62a7ef908d"
verify_immutable "scripts/pg-ci/v3-authentic/04_20261120100000_sarvex_first_admin_bootstrap.sql" "eaf3183ee3e6c874ee7f7dbe795c8b4f14105cba5c57239a66340020d9af6b92"
verify_immutable "scripts/pg-ci/v3-authentic/05_20261120110000_sarvex_performance_tuning_v1.sql" "d1c72cc32953be95a8ba672e72e1fd8827a7f6f1124fd7c1e7d539b14b90bdea"
pass "All 11 immutable V4/V4.1/V4.1.1/V4.1.2/V4.1.3/V4.1.4 and V3-authentic baseline SHA-256 hashes match."

# ----------------------------------------------------------------------------
# 2. Runner REQUIRED_SQL_FILES & SHA-256 manifest completeness + disk match
# ----------------------------------------------------------------------------
grep -qF "\"${REPAIR_SQL}\"" "$RUNNER_SH" || fail "Runner REQUIRED_SQL_FILES missing ${REPAIR_SQL}"
grep -qF "\"${HARDENING_SQL}\"" "$RUNNER_SH" || fail "Runner REQUIRED_SQL_FILES missing ${HARDENING_SQL}"
grep -qF "\"${V414_SQL}\"" "$RUNNER_SH" || fail "Runner REQUIRED_SQL_FILES missing ${V414_SQL}"
grep -qF "\"${V415_SQL}\"" "$RUNNER_SH" || fail "Runner REQUIRED_SQL_FILES missing ${V415_SQL}"
grep -qE "psql.*\${REPAIR_SQL}|${REPAIR_SQL}" "$RUNNER_SH" || fail "Runner does not reference ${REPAIR_SQL} execution"
grep -qF "${HARDENING_SQL}" "$RUNNER_SH" || fail "Runner does not reference ${HARDENING_SQL} execution"
grep -qF "${V414_SQL}" "$RUNNER_SH" || fail "Runner does not reference ${V414_SQL} execution"
grep -qF "${V415_SQL}" "$RUNNER_SH" || fail "Runner does not reference ${V415_SQL} execution"

RUNNER_REQ_LIST="$(mktemp)"
RUNNER_SHA_LIST="$(mktemp)"
WF_REQ_LIST="$(mktemp)"
WF_SHA_LIST="$(mktemp)"
SQL_NO_COMMENTS="$(mktemp)"
V413_NO_COMMENTS="$(mktemp)"
V414_NO_COMMENTS="$(mktemp)"
V415_NO_COMMENTS="$(mktemp)"
trap 'rm -f "$RUNNER_REQ_LIST" "$RUNNER_SHA_LIST" "$WF_REQ_LIST" "$WF_SHA_LIST" "$SQL_NO_COMMENTS" "$V413_NO_COMMENTS" "$V414_NO_COMMENTS" "$V415_NO_COMMENTS"' EXIT

awk '
  /^REQUIRED_SQL_FILES=\(/ { in_arr=1; next }
  in_arr && /^\)/ { exit }
  in_arr && /"/ {
    gsub(/^[[:space:]]*"/, "");
    gsub(/".*$/, "");
    if (length($0) > 0) print $0;
  }
' "$RUNNER_SH" | sort -u > "$RUNNER_REQ_LIST"

awk '
  /^[[:space:]]*verify_artifact_sha256 "/ {
    line=$0;
    sub(/^[[:space:]]*verify_artifact_sha256 "/, "", line);
    split(line, parts, /"[[:space:]]+"/);
    file=parts[1];
    sha=parts[2];
    sub(/".*$/, "", sha);
    print file "|" sha;
  }
' "$RUNNER_SH" | sort -u > "$RUNNER_SHA_LIST"

if [ "$(cut -d'|' -f1 "$RUNNER_SHA_LIST" | sort -u | diff -u "$RUNNER_REQ_LIST" - | wc -l)" -ne 0 ]; then
  fail "Runner REQUIRED_SQL_FILES and verify_artifact_sha256 list do not match."
fi

while IFS='|' read -r rfile rsha; do
  [ -f "$rfile" ] || fail "Runner manifest file missing on disk: $rfile"
  actual_sha="$(compute_sha256 "$rfile")"
  if [ "$actual_sha" != "$rsha" ]; then
    fail "Runner SHA-256 mismatch for $rfile (expected $rsha, got $actual_sha)"
  fi
done < "$RUNNER_SHA_LIST"
pass "Runner REQUIRED_SQL_FILES and SHA-256 manifest include $REPAIR_SQL, $HARDENING_SQL, $V414_SQL & $V415_SQL and match disk."

# ----------------------------------------------------------------------------
# 3. Workflow required-file loop & SHA-256 manifest completeness + disk match
# ----------------------------------------------------------------------------
awk '
  /for required_file in/ { in_loop=1; next }
  in_loop && /; do/ {
    gsub(/; do.*/, "");
    gsub(/^[[:space:]]+|[[:space:]]+$/, "");
    if (length($0) > 0) print $0;
    exit;
  }
  in_loop {
    gsub(/\\$/, "");
    gsub(/^[[:space:]]+|[[:space:]]+$/, "");
    if (length($0) > 0) print $0;
  }
' "$WORKFLOW_YML" | sort -u > "$WF_REQ_LIST"

awk '
  /sha256sum --check <<'\''EOF'\''/ { in_sha=1; next }
  in_sha && /^[[:space:]]*EOF[[:space:]]*$/ { exit }
  in_sha {
    gsub(/^[[:space:]]+|[[:space:]]+$/, "");
    if (length($0) > 0) {
      split($0, parts, /[[:space:]]+/);
      print parts[2] "|" parts[1];
    }
  }
' "$WORKFLOW_YML" | sort -u > "$WF_SHA_LIST"

grep -qxF "$REPAIR_SQL" "$WF_REQ_LIST" || fail "Workflow required-file loop missing $REPAIR_SQL"
grep -qxF "$HARDENING_SQL" "$WF_REQ_LIST" || fail "Workflow required-file loop missing $HARDENING_SQL"
grep -qxF "$V414_SQL" "$WF_REQ_LIST" || fail "Workflow required-file loop missing $V414_SQL"
grep -qxF "$V415_SQL" "$WF_REQ_LIST" || fail "Workflow required-file loop missing $V415_SQL"
grep -qxF "scripts/pg-ci/verify-v4_1_2-storage-static.sh" "$WF_REQ_LIST" || fail "Workflow required-file loop missing scripts/pg-ci/verify-v4_1_2-storage-static.sh"
grep -qE "^${REPAIR_SQL}\|" "$WF_SHA_LIST" || fail "Workflow SHA-256 manifest missing $REPAIR_SQL"
grep -qE "^${HARDENING_SQL}\|" "$WF_SHA_LIST" || fail "Workflow SHA-256 manifest missing $HARDENING_SQL"
grep -qE "^${V414_SQL}\|" "$WF_SHA_LIST" || fail "Workflow SHA-256 manifest missing $V414_SQL"
grep -qE "^${V415_SQL}\|" "$WF_SHA_LIST" || fail "Workflow SHA-256 manifest missing $V415_SQL"

if [ "$(cut -d'|' -f1 "$WF_SHA_LIST" | sort -u | diff -u "$WF_REQ_LIST" - | wc -l)" -ne 0 ]; then
  fail "Workflow required-file loop and SHA-256 manifest sets do not match."
fi

while read -r rfile; do
  grep -qxF "$rfile" "$WF_REQ_LIST" || fail "Runner SQL file $rfile missing from workflow required-file loop"
done < "$RUNNER_REQ_LIST"

while IFS='|' read -r wfile wsha; do
  [ -f "$wfile" ] || fail "Workflow manifest file missing on disk: $wfile"
  actual_sha="$(compute_sha256 "$wfile")"
  if [ "$actual_sha" != "$wsha" ]; then
    fail "Workflow SHA-256 mismatch for $wfile (expected $wsha, got $actual_sha)"
  fi
done < "$WF_SHA_LIST"
pass "Workflow required-file list and SHA-256 manifest include $REPAIR_SQL, $HARDENING_SQL, $V414_SQL & $V415_SQL, cover all runner SQL files, and match disk."

# ----------------------------------------------------------------------------
# 4. Static SQL invariants on 20261201065641_sarvex_storage_policy_repair_v4_1_2.sql
# ----------------------------------------------------------------------------
sed 's/--.*$//' "$REPAIR_SQL" > "$SQL_NO_COMMENTS"

# 4a. Policy count & AS RESTRICTIVE + TO authenticated + exact helper expressions
POLICY_COUNT="$(grep -ciE '^[[:space:]]*CREATE[[:space:]]+POLICY' "$SQL_NO_COMMENTS")"
[ "$POLICY_COUNT" -eq 3 ] || fail "Expected exactly 3 CREATE POLICY statements, found $POLICY_COUNT"

for op in INSERT UPDATE DELETE; do
  grep -qF "\"SARVEX write freeze and active shop guard (${op})\"" "$SQL_NO_COMMENTS" || fail "Missing SARVEX storage policy for ${op}"
done

# Ensure all 3 CREATE POLICY blocks specify AS RESTRICTIVE and TO authenticated and use V4.1.1 helper
awk '
  BEGIN { IGNORECASE=1; in_pol=0; seen=0; }
  /CREATE[[:space:]]+POLICY/ { in_pol=1; buf=$0; seen++; next }
  in_pol {
    buf = buf "\n" $0;
    if (/;/) {
      if (buf !~ /ON[[:space:]]+storage\.objects/) { print "Missing storage.objects target in policy #" seen > "/dev/stderr"; exit 1 }
      if (buf !~ /AS[[:space:]]+RESTRICTIVE/) { print "Missing AS RESTRICTIVE in policy #" seen > "/dev/stderr"; exit 1 }
      if (buf !~ /TO[[:space:]]+authenticated/) { print "Missing TO authenticated in policy #" seen > "/dev/stderr"; exit 1 }
      if (buf !~ /public\.can_write_marketplace_storage_object\(bucket_id\)/) { print "Missing exact V4.1.1 helper expression in policy #" seen > "/dev/stderr"; exit 1 }
      in_pol=0;
    }
  }
' "$SQL_NO_COMMENTS" || fail "CREATE POLICY AST check failed."
pass "All 3 policies target storage.objects, use AS RESTRICTIVE + TO authenticated, and preserve exact V4.1.1 helper expressions."

# 4b. No ownership changes, elevated role grants, ALTER TABLE, or removed ownership gate regression
if grep -qiE '\bOWNER[[:space:]]+TO\b|\bGRANT\b|\bREVOKE\b|\bALTER[[:space:]]+(TABLE|ROLE|USER|SCHEMA|DATABASE)\b|\bCREATE[[:space:]]+(ROLE|USER)\b' "$SQL_NO_COMMENTS"; then
  fail "Disallowed ownership/role/table DDL detected in $REPAIR_SQL"
fi

if grep -qiE 'pg_has_role|rolsuper|v_can_manage_storage' "$SQL_NO_COMMENTS"; then
  fail "Disallowed legacy ownership/member/superuser pre-check detected in $REPAIR_SQL"
fi
pass "Zero ownership changes, elevated role grants, ALTER TABLE DDL, or legacy ownership gates in $REPAIR_SQL."

# 4c. Existing V4 PERMISSIVE policies are NOT dropped or rewritten
V4_PERMISSIVE_POLICIES=(
  "Public can view product images"
  "Approved sellers upload product images"
  "Approved sellers update own product images"
  "Approved sellers delete own product images"
  "Admins manage all product images"
  "Sellers upload own KYC documents"
  "Sellers view own KYC documents"
  "Sellers update own KYC documents"
  "Sellers delete own KYC documents"
  "Admins manage all KYC documents"
)
for pol_name in "${V4_PERMISSIVE_POLICIES[@]}"; do
  if grep -qiF "$pol_name" "$SQL_NO_COMMENTS"; then
    fail "Existing V4 PERMISSIVE policy referenced in $REPAIR_SQL: $pol_name"
  fi
done
if grep -qiE '\bPERMISSIVE\b' "$SQL_NO_COMMENTS"; then
  fail "Unexpected PERMISSIVE keyword in SQL of $REPAIR_SQL"
fi
pass "All 10 existing V4 PERMISSIVE Storage policies remain untouched."

# 4d. Narrowly scoped 42501 handler & single atomic sub-block around all 3 policies
EXCEPTION_COUNT="$(grep -ciE '^[[:space:]]*EXCEPTION\b' "$SQL_NO_COMMENTS")"
[ "$EXCEPTION_COUNT" -eq 1 ] || fail "Expected exactly 1 EXCEPTION block, found $EXCEPTION_COUNT"

INSUFF_COUNT="$(grep -ciE '^[[:space:]]*WHEN[[:space:]]+insufficient_privilege[[:space:]]+THEN' "$SQL_NO_COMMENTS")"
[ "$INSUFF_COUNT" -eq 1 ] || fail "Expected exactly 1 'WHEN insufficient_privilege THEN' handler, found $INSUFF_COUNT"

if grep -qiE 'WHEN[[:space:]]+OTHERS' "$SQL_NO_COMMENTS"; then
  fail "Broad WHEN OTHERS exception handler detected in $REPAIR_SQL"
fi

# Verify all 3 DROP/CREATE POLICY pairs occur between inner BEGIN and EXCEPTION WHEN insufficient_privilege
awk '
  BEGIN { IGNORECASE=1; in_sub=0; drops=0; creates=0; saw_exc=0; }
  /^[[:space:]]*BEGIN[[:space:]]*$/ {
    # Track inner BEGIN inside DO block (outer BEGIN; has semicolon)
    in_sub=1; drops=0; creates=0; next
  }
  in_sub && /DROP[[:space:]]+POLICY[[:space:]]+IF[[:space:]]+EXISTS/ { drops++; next }
  in_sub && /CREATE[[:space:]]+POLICY/ { creates++; next }
  in_sub && /^[[:space:]]*EXCEPTION[[:space:]]*$/ {
    saw_exc=1;
    if (drops != 3 || creates != 3) {
      print "Expected 3 DROP + 3 CREATE POLICY inside single atomic sub-block before EXCEPTION (drops=" drops ", creates=" creates ")" > "/dev/stderr";
      exit 1;
    }
    in_sub=0;
  }
  END {
    if (saw_exc != 1) {
      print "Did not detect expected atomic sub-block ending in EXCEPTION" > "/dev/stderr";
      exit 1;
    }
  }
' "$SQL_NO_COMMENTS" || fail "Atomicity check around 3 policy operations failed."
pass "Single narrowly-scoped 42501 (insufficient_privilege) atomic sub-block verified around all 3 policies."

# 4e. Explicit warnings for RLS-disabled, missing helper, skipped schema/table/42501, and no write enablement
grep -qF "CRITICAL_STORAGE_RLS_DISABLED" "$SQL_NO_COMMENTS" || fail "Missing CRITICAL_STORAGE_RLS_DISABLED warning"
grep -qF "MISSING_STORAGE_HELPER" "$SQL_NO_COMMENTS" || fail "Missing MISSING_STORAGE_HELPER warning"
grep -qF "SKIPPED_STORAGE_FREEZE_POLICY" "$SQL_NO_COMMENTS" || fail "Missing SKIPPED_STORAGE_FREEZE_POLICY warning"
grep -qE "relrowsecurity" "$SQL_NO_COMMENTS" || fail "Missing pg_class.relrowsecurity inspection"

if grep -qiE '\bmarketplace_writes_enabled\b|\bmarketplace_runtime_controls\b' "$SQL_NO_COMMENTS"; then
  fail "$REPAIR_SQL must not touch marketplace_runtime_controls / marketplace_writes_enabled"
fi
pass "Explicit warnings for RLS-disabled & missing-helper cases verified, and write-freeze controls remain untouched."

# ----------------------------------------------------------------------------
# 5. Static SQL invariants on 20261201071500_sarvex_final_hardening_v4_1_3.sql
# ----------------------------------------------------------------------------
sed 's/--.*$//' "$HARDENING_SQL" > "$V413_NO_COMMENTS"

grep -qF "public.vote_review_helpful(p_review_id UUID)" "$V413_NO_COMMENTS" || fail "Missing hardened vote_review_helpful in $HARDENING_SQL"
grep -qF "public.claim_sarvex_admin_seat()" "$V413_NO_COMMENTS" || fail "Missing hardened claim_sarvex_admin_seat in $HARDENING_SQL"
grep -qF "public.can_write_marketplace_storage_object(p_bucket_id TEXT)" "$V413_NO_COMMENTS" || fail "Missing tightened can_write_marketplace_storage_object in $HARDENING_SQL"

for fn_acl in "public.vote_review_helpful(UUID)" "public.claim_sarvex_admin_seat()" "public.can_write_marketplace_storage_object(TEXT)"; do
  grep -qF "REVOKE ALL ON FUNCTION ${fn_acl} FROM PUBLIC, anon, service_role;" "$V413_NO_COMMENTS" || fail "Missing REVOKE ALL FROM PUBLIC, anon, service_role on ${fn_acl}"
  grep -qF "GRANT EXECUTE ON FUNCTION ${fn_acl} TO authenticated;" "$V413_NO_COMMENTS" || fail "Missing GRANT EXECUTE TO authenticated on ${fn_acl}"
done

grep -qF "'product-images'" "$V413_NO_COMMENTS" || fail "Missing explicit product-images allowlist in $HARDENING_SQL"
grep -qF "'seller-kyc-documents'" "$V413_NO_COMMENTS" || fail "Missing explicit seller-kyc-documents allowlist in $HARDENING_SQL"
grep -qF "deleted_at IS NULL" "$V413_NO_COMMENTS" || fail "Missing auth.users deleted_at IS NULL check in claim_sarvex_admin_seat"

if grep -qiE '\bmarketplace_writes_enabled\b|\bmarketplace_runtime_controls\b' "$V413_NO_COMMENTS"; then
  fail "$HARDENING_SQL must not alter marketplace_runtime_controls / marketplace_writes_enabled"
fi

# Verify NULL/unknown bucket rejection appears BEFORE ADMIN_HUMAN / DBA_DIRECT allow branch
awk '
  /CREATE OR REPLACE FUNCTION public\.can_write_marketplace_storage_object/ { in_fn=1; saw_allow=0; saw_admin=0; next }
  in_fn && /^\$\$;$/ { exit }
  in_fn && /p_bucket_id NOT IN \(/ {
    if (saw_admin) {
      print "Bucket allowlist check appeared AFTER ADMIN_HUMAN/DBA_DIRECT branch" > "/dev/stderr";
      exit 1;
    }
    saw_allow=1;
  }
  in_fn && /DBA_DIRECT.*ADMIN_HUMAN/ {
    if (!saw_allow) {
      print "ADMIN_HUMAN/DBA_DIRECT branch appeared BEFORE bucket allowlist check" > "/dev/stderr";
      exit 1;
    }
    saw_admin=1;
  }
  END {
    if (!saw_allow || !saw_admin) {
      print "Did not detect ordered bucket allowlist and ADMIN_HUMAN/DBA_DIRECT branches" > "/dev/stderr";
      exit 1;
    }
  }
' "$V413_NO_COMMENTS" || fail "can_write_marketplace_storage_object bucket allowlist ordering check failed."
pass "Hardened V4.1.3 RPC ACLs, write-freeze gates, ordered storage bucket allowlist, and control immutability verified."

# ----------------------------------------------------------------------------
# 6. Static SQL invariants on 20261201073500_sarvex_storage_fail_closed_v4_1_4.sql
# ----------------------------------------------------------------------------
sed 's/--.*$//' "$V414_SQL" > "$V414_NO_COMMENTS"

V414_POLICY_COUNT="$(grep -ciE '^[[:space:]]*CREATE[[:space:]]+POLICY' "$V414_NO_COMMENTS")"
[ "$V414_POLICY_COUNT" -eq 3 ] || fail "Expected exactly 3 CREATE POLICY statements in $V414_SQL, found $V414_POLICY_COUNT"

for op in INSERT UPDATE DELETE; do
  grep -qF "\"SARVEX write freeze and active shop guard (${op})\"" "$V414_NO_COMMENTS" || fail "Missing SARVEX storage policy for ${op} in $V414_SQL"
done

awk '
  BEGIN { IGNORECASE=1; in_pol=0; seen=0; }
  /CREATE[[:space:]]+POLICY/ { in_pol=1; buf=$0; seen++; next }
  in_pol {
    buf = buf "\n" $0;
    if (/;/) {
      if (buf !~ /ON[[:space:]]+storage\.objects/) { print "Missing storage.objects target in V4.1.4 policy #" seen > "/dev/stderr"; exit 1 }
      if (buf !~ /AS[[:space:]]+RESTRICTIVE/) { print "Missing AS RESTRICTIVE in V4.1.4 policy #" seen > "/dev/stderr"; exit 1 }
      if (buf !~ /TO[[:space:]]+authenticated/) { print "Missing TO authenticated in V4.1.4 policy #" seen > "/dev/stderr"; exit 1 }
      if (buf !~ /public\.can_write_marketplace_storage_object\(bucket_id\)/) { print "Missing helper expression in V4.1.4 policy #" seen > "/dev/stderr"; exit 1 }
      in_pol=0;
    }
  }
' "$V414_NO_COMMENTS" || fail "V4.1.4 CREATE POLICY AST check failed."

if grep -qiE '\bOWNER[[:space:]]+TO\b|\bGRANT\b|\bREVOKE\b|\bALTER[[:space:]]+(TABLE|ROLE|USER|SCHEMA|DATABASE)\b|\bCREATE[[:space:]]+(ROLE|USER)\b|\bAS[[:space:]]+PERMISSIVE\b|'\''PERMISSIVE'\''' "$V414_NO_COMMENTS"; then
  fail "Disallowed ownership/role/table/permissive DDL detected in $V414_SQL"
fi

for pol_name in "${V4_PERMISSIVE_POLICIES[@]}"; do
  if grep -qiF "$pol_name" "$V414_NO_COMMENTS"; then
    fail "Existing V4 PERMISSIVE policy referenced in $V414_SQL: $pol_name"
  fi
done

if grep -qiE 'WHEN[[:space:]]+OTHERS' "$V414_NO_COMMENTS"; then
  fail "Broad WHEN OTHERS exception handler detected in $V414_SQL"
fi

if grep -qiE 'RAISE[[:space:]]+WARNING[[:space:]]+.*(CRITICAL_STORAGE_RLS_DISABLED|SKIPPED_STORAGE_FREEZE_POLICY)' "$V414_NO_COMMENTS"; then
  fail "$V414_SQL must fail closed (RAISE EXCEPTION), not warn-and-skip on RLS disabled or policy install failure"
fi

grep -qE 'RAISE[[:space:]]+EXCEPTION[[:space:]]+.*CRITICAL_STORAGE_RLS_DISABLED' "$V414_NO_COMMENTS" || fail "Missing fail-closed CRITICAL_STORAGE_RLS_DISABLED exception in $V414_SQL"
grep -qE 'RAISE[[:space:]]+EXCEPTION[[:space:]]+.*STORAGE_FREEZE_POLICY_INSTALL_FAILED' "$V414_NO_COMMENTS" || fail "Missing fail-closed STORAGE_FREEZE_POLICY_INSTALL_FAILED exception in $V414_SQL"
grep -qE 'RAISE[[:space:]]+EXCEPTION[[:space:]]+.*STORAGE_FREEZE_POLICY_MISSING' "$V414_NO_COMMENTS" || fail "Missing fail-closed STORAGE_FREEZE_POLICY_MISSING exception in $V414_SQL"

if grep -qiE '\bmarketplace_writes_enabled\b|\bmarketplace_runtime_controls\b' "$V414_NO_COMMENTS"; then
  fail "$V414_SQL must not alter marketplace_runtime_controls / marketplace_writes_enabled"
fi
pass "V4.1.4 fail-closed storage RLS/42501 invariants verified without ownership/grant bypass."

# ----------------------------------------------------------------------------
# 6b. Static SQL invariants on 20261201080000_sarvex_storage_hardening_v4_1_5.sql
# ----------------------------------------------------------------------------
sed 's/--.*$//' "$V415_SQL" > "$V415_NO_COMMENTS"

V415_POLICY_COUNT="$(grep -ciE '^[[:space:]]*CREATE[[:space:]]+POLICY' "$V415_NO_COMMENTS")"
[ "$V415_POLICY_COUNT" -eq 3 ] || fail "Expected exactly 3 CREATE POLICY statements in $V415_SQL, found $V415_POLICY_COUNT"

for op in INSERT UPDATE DELETE; do
  grep -qF "\"SARVEX write freeze and active shop guard (${op})\"" "$V415_NO_COMMENTS" || fail "Missing SARVEX storage policy for ${op} in $V415_SQL"
done

awk '
  BEGIN { IGNORECASE=1; in_pol=0; seen=0; }
  /CREATE[[:space:]]+POLICY/ { in_pol=1; buf=$0; seen++; next }
  in_pol {
    buf = buf "\n" $0;
    if (/;/) {
      if (buf !~ /ON[[:space:]]+storage\.objects/) { print "Missing storage.objects target in V4.1.5 policy #" seen > "/dev/stderr"; exit 1 }
      if (buf !~ /AS[[:space:]]+RESTRICTIVE/) { print "Missing AS RESTRICTIVE in V4.1.5 policy #" seen > "/dev/stderr"; exit 1 }
      if (buf !~ /TO[[:space:]]+authenticated/) { print "Missing TO authenticated in V4.1.5 policy #" seen > "/dev/stderr"; exit 1 }
      if (buf !~ /public\.can_write_marketplace_storage_object\(bucket_id\)/) { print "Missing helper expression in V4.1.5 policy #" seen > "/dev/stderr"; exit 1 }
      in_pol=0;
    }
  }
' "$V415_NO_COMMENTS" || fail "V4.1.5 CREATE POLICY AST check failed."

if grep -qiE '\bOWNER[[:space:]]+TO\b|\bGRANT\b|\bREVOKE\b|\bALTER[[:space:]]+(TABLE|ROLE|USER|SCHEMA|DATABASE)\b|\bCREATE[[:space:]]+(ROLE|USER)\b|\bAS[[:space:]]+PERMISSIVE\b|'\''PERMISSIVE'\''' "$V415_NO_COMMENTS"; then
  fail "Disallowed ownership/role/table/permissive DDL detected in $V415_SQL"
fi

for pol_name in "${V4_PERMISSIVE_POLICIES[@]}"; do
  if grep -qiF "$pol_name" "$V415_NO_COMMENTS"; then
    fail "Existing V4 PERMISSIVE policy referenced in $V415_SQL: $pol_name"
  fi
done

if grep -qiE 'WHEN[[:space:]]+OTHERS' "$V415_NO_COMMENTS"; then
  fail "Broad WHEN OTHERS exception handler detected in $V415_SQL"
fi

if grep -qiE 'RAISE[[:space:]]+WARNING[[:space:]]+.*(CRITICAL_STORAGE_RLS_DISABLED|SKIPPED_STORAGE_FREEZE_POLICY)' "$V415_NO_COMMENTS"; then
  fail "$V415_SQL must fail closed (RAISE EXCEPTION), not warn-and-skip on RLS disabled or policy install failure"
fi

if grep -qF "~ 'can_write_marketplace_storage_object" "$V415_NO_COMMENTS"; then
  fail "$V415_SQL must not use unanchored substring regex for storage policy expressions"
fi

grep -qE 'RAISE[[:space:]]+EXCEPTION[[:space:]]+.*CRITICAL_STORAGE_RLS_DISABLED' "$V415_NO_COMMENTS" || fail "Missing fail-closed CRITICAL_STORAGE_RLS_DISABLED exception in $V415_SQL"
grep -qE 'RAISE[[:space:]]+EXCEPTION[[:space:]]+.*STORAGE_HELPER_SHADOW_DETECTED' "$V415_NO_COMMENTS" || fail "Missing fail-closed STORAGE_HELPER_SHADOW_DETECTED exception in $V415_SQL"
grep -qE 'RAISE[[:space:]]+EXCEPTION[[:space:]]+.*STORAGE_FREEZE_POLICY_INSTALL_FAILED' "$V415_NO_COMMENTS" || fail "Missing fail-closed STORAGE_FREEZE_POLICY_INSTALL_FAILED exception in $V415_SQL"
grep -qE 'RAISE[[:space:]]+EXCEPTION[[:space:]]+.*STORAGE_FREEZE_POLICY_MISSING' "$V415_NO_COMMENTS" || fail "Missing fail-closed STORAGE_FREEZE_POLICY_MISSING exception in $V415_SQL"
grep -qF "p.qual IS NULL" "$V415_NO_COMMENTS" || fail "Missing p.qual IS NULL INSERT assertion in $V415_SQL"
grep -qF "p.with_check IS NULL" "$V415_NO_COMMENTS" || fail "Missing p.with_check IS NULL DELETE assertion in $V415_SQL"

if grep -qiE '\bmarketplace_writes_enabled\b|\bmarketplace_runtime_controls\b' "$V415_NO_COMMENTS"; then
  fail "$V415_SQL must not alter marketplace_runtime_controls / marketplace_writes_enabled"
fi
pass "V4.1.5 strict normalized storage expression & fail-closed invariants verified."

# ----------------------------------------------------------------------------
# 7. Verify 08-v4_1-security-functional-tests.sql & runner Step 15A-49 invariants
# ----------------------------------------------------------------------------
grep -qF "can_write_marketplace_storage_object('unknown-bucket')" "$FUNC_TEST_SQL" || fail "Missing unknown-bucket test in $FUNC_TEST_SQL"
grep -qF "can_write_marketplace_storage_object(NULL)" "$FUNC_TEST_SQL" || fail "Missing NULL-bucket test in $FUNC_TEST_SQL"
grep -qF "v413-claim-admin@example.test" "$FUNC_TEST_SQL" || fail "Missing positive claim_sarvex_admin_seat test in $FUNC_TEST_SQL"
grep -qF "v413-deleted-admin@example.test" "$FUNC_TEST_SQL" || fail "Missing deleted_at rejection claim_sarvex_admin_seat test in $FUNC_TEST_SQL"
grep -qF "v415-unconfirmed-admin@example.test" "$FUNC_TEST_SQL" || fail "Missing unconfirmed email claim_sarvex_admin_seat test in $FUNC_TEST_SQL"
grep -qF "already_claimed" "$FUNC_TEST_SQL" || fail "Missing idempotent re-claim assertion in $FUNC_TEST_SQL"

# Step 15A-49 static order guard: maintenance_context must precede auth.users insert in BOTH 08 test and runner Phase 5 seed (wrapped in BEGIN..COMMIT)
awk '
  /INSERT INTO sarvex_internal\.maintenance_context/ && !saw_maint { saw_maint=NR }
  /INSERT INTO auth\.users/ && !saw_auth { saw_auth=NR }
  END {
    if (!saw_maint || !saw_auth || saw_maint >= saw_auth) {
      print "08 test auth.users insert must be preceded by maintenance_context" > "/dev/stderr";
      exit 1;
    }
  }
' "$FUNC_TEST_SQL" || fail "Step 15A-49 seed order check failed in $FUNC_TEST_SQL"

awk '
  /Seeding isolated concurrency test fixtures/ { in_seed=1; next }
  in_seed && /^BEGIN;$/ { saw_begin=NR; next }
  in_seed && /INSERT INTO sarvex_internal\.maintenance_context/ { saw_maint=NR; next }
  in_seed && /INSERT INTO auth\.users/ { saw_auth=NR; next }
  in_seed && /^COMMIT;$/ { saw_commit=NR; exit }
  END {
    if (!saw_begin || !saw_maint || !saw_auth || !saw_commit || !(saw_begin < saw_maint && saw_maint < saw_auth && saw_auth < saw_commit)) {
      print "Runner Phase 5 seed must wrap BEGIN -> maintenance_context -> auth.users -> COMMIT" > "/dev/stderr";
      exit 1;
    }
  }
' "$RUNNER_SH" || fail "Step 15A-49 Phase 5 transaction/seed-order check failed in $RUNNER_SH"

# Step 15A-51 static order guard: S6 must run V4.1.5 directly on tampered STORAGE_NEG_DB + post-asserts BEFORE V4.1.2 cleanup
awk '
  /^# S6:/ { in_s6=1; next }
  in_s6 && /STORAGE_FREEZE_POLICY_INSTALL_FAILED/ { after_nonowner=NR; next }
  in_s6 && after_nonowner && /-f "20261201080000_sarvex_storage_hardening_v4_1_5\.sql"/ && !saw_direct_v415 { saw_direct_v415=NR; next }
  in_s6 && saw_direct_v415 && /-f "scripts\/pg-ci\/10-v4_1-post-asserts\.sql"/ && !saw_direct_assert { saw_direct_assert=NR; next }
  in_s6 && after_nonowner && /-f "20261201065641_sarvex_storage_policy_repair_v4_1_2\.sql"/ && !saw_cleanup_v412 { saw_cleanup_v412=NR; next }
  END {
    if (!after_nonowner || !saw_direct_v415 || !saw_direct_assert) {
      print "S6 must execute V4.1.5 directly followed by 10-v4_1-post-asserts.sql after non-owner 42501 failure" > "/dev/stderr";
      exit 1;
    }
    if (saw_cleanup_v412 && (saw_cleanup_v412 < saw_direct_v415 || saw_cleanup_v412 < saw_direct_assert)) {
      print "S6 ran V4.1.2 before direct V4.1.5 remediation & post-asserts completed" > "/dev/stderr";
      exit 1;
    }
  }
' "$RUNNER_SH" || fail "Step 15A-51 S6 direct V4.1.5 tamper-recovery order check failed in $RUNNER_SH"

pass "V4.1.3/V4.1.5 functional test coverage, Step 15A-49 seed-order, and Step 15A-51 S6 direct V4.1.5 recovery invariants verified."

printf '[static-check] ALL STATIC CHECKS PASSED FOR %s, %s, %s, AND %s\n' "$REPAIR_SQL" "$HARDENING_SQL" "$V414_SQL" "$V415_SQL"
