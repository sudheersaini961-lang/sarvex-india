-- ============================================================================
-- SARVEX CI NEGATIVE FAIL-CLOSED TAMPER HARNESS (HELPER SNIPPETS)
-- Used by run-postgres-tests.sh to verify supabase-production-migration.sql
-- aborts with explicit security/catalog errors when catalog tampering exists.
-- ============================================================================
-- Marker check: verifies psql executes cleanly when invoked directly; actual
-- negative fault-injection scenarios are orchestrated per-case in
-- scripts/pg-ci/run-postgres-tests.sh against disposable databases.
SELECT 'negative_harness_ready' AS status;
