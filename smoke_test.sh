#!/bin/bash
set -euo pipefail

PG_USER="${PG_USER:-postgres}"
PG_PASSWORD="${PG_PASSWORD:-postgres}"
PG_HOST="${PG_HOST:-localhost}"
PG_PORT="${PG_PORT:-5432}"
PG_DATABASE="${PG_DATABASE:-postgres}"
TEST_SERVER_NAME="${TEST_SERVER_NAME:-stripe_server_smoke}"
TEST_TABLE_NAME="${TEST_TABLE_NAME:-stripe_customers_smoke}"
RUN_INSTALL="${RUN_INSTALL:-false}"
KEEP_OBJECTS="${KEEP_OBJECTS:-false}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

psql_cmd() {
    PGPASSWORD="$PG_PASSWORD" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$PG_DATABASE" "$@"
}

cleanup() {
    if [ "$KEEP_OBJECTS" = true ]; then
        return 0
    fi
    psql_cmd -v ON_ERROR_STOP=1 <<EOF
DROP FOREIGN TABLE IF EXISTS ${TEST_TABLE_NAME};
DROP SERVER IF EXISTS ${TEST_SERVER_NAME} CASCADE;
EOF
}

if [ "$RUN_INSTALL" = true ]; then
    "$SCRIPT_DIR/install_supabase_fdw.sh" --fdw stripe_fdw
fi

trap cleanup EXIT

psql_cmd -v ON_ERROR_STOP=1 <<EOF
CREATE EXTENSION IF NOT EXISTS wrappers;
DROP FOREIGN TABLE IF EXISTS ${TEST_TABLE_NAME};
DROP SERVER IF EXISTS ${TEST_SERVER_NAME} CASCADE;

CREATE SERVER ${TEST_SERVER_NAME}
  FOREIGN DATA WRAPPER stripe_wrapper
  OPTIONS (api_key 'sk_test_xxx');

CREATE FOREIGN TABLE ${TEST_TABLE_NAME} (
  id text,
  email text,
  name text
) SERVER ${TEST_SERVER_NAME}
  OPTIONS (object 'customers');
EOF

psql_cmd -v ON_ERROR_STOP=1 -P pager=off <<EOF
SELECT srvname, fdwname
FROM pg_foreign_server s
JOIN pg_foreign_data_wrapper w ON w.oid = s.srvfdw
WHERE srvname = '${TEST_SERVER_NAME}';

SELECT foreign_table_schema, foreign_table_name, foreign_server_name
FROM information_schema.foreign_tables
WHERE foreign_table_name = '${TEST_TABLE_NAME}';
EOF
