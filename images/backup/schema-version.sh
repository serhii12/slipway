#!/usr/bin/env bash
# Prints the newest migration that the live database has applied. The
# rollback workflow reads it to tell which migrations ran in production.
set -euo pipefail

: "${DATABASE_URL:?}"
psql "$DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 \
  -v mschema="${MIGRATIONS_SCHEMA:-public}" \
  -v mtable="${MIGRATIONS_TABLE:-schema_migrations}" \
  -v mcol="${MIGRATIONS_COLUMN:-id}" \
  -f "${MIGRATION_SQL:-/migration.sql}"
