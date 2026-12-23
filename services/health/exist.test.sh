#!/usr/bin/env bash
# exist.test.sh — validate that the health database answers, and that Grafana's read-only
# login can read it and nothing more.
#
# See .claude/reference/testing.md for the convention.

set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../../src/test" && pwd)/exist-test.sh"
exist_self_elevate
exist_test_init "health" EXIST_IS_SERVICES_HEALTH
skip_if_disabled

pg_auth_probe "health-postgres auth" health-postgres 5432 health "${HEALTH_POSTGRES_PASSWORD:-}" health

# health_reader and the tables exist only after health_ingest's first run.
q() { PGPASSWORD="$1" PGCONNECT_TIMEOUT=5 psql -h health-postgres -U "$2" -d health -tAc "$3" 2>&1; }
if [ "$(q "${HEALTH_POSTGRES_PASSWORD:-}" health "SELECT count(*) FROM pg_roles WHERE rolname = 'health_reader'")" != 1 ]; then
    skip "health_reader reads the readings" "no payload yet: health_ingest makes the tables and the login on its first run"
    finish
fi
if q "${HEALTH_READER_PASSWORD:-}" health_reader "SELECT count(*) FROM daily" | grep -qE '^[0-9]+$'; then
    ok "health_reader reads the readings"
else
    fail "health_reader reads the readings" "$(q "${HEALTH_READER_PASSWORD:-}" health_reader 'SELECT 1' | head -n 1)" \
         "HEALTH_READER_PASSWORD in services/health/.env; health_ingest sets it on each run"
fi
# Read-only: Grafana's login is refused a write.
# psql exits 1 on the refusal, so its answer is read before it is matched.
out="$(q "${HEALTH_READER_PASSWORD:-}" health_reader "CREATE TABLE exist_test_write (x int)" || true)"
if grep -q 'permission denied' <<<"$out"; then
    ok "health_reader cannot write"
else
    q "${HEALTH_POSTGRES_PASSWORD:-}" health "DROP TABLE IF EXISTS exist_test_write" >/dev/null || true
    fail "health_reader cannot write" "a CREATE TABLE as health_reader was not refused" "health_reader is granted SELECT only (lib/health/schema.sql)"
fi

finish
