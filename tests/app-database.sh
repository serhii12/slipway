#!/usr/bin/env bash
# Tests what scripts/app-database.sh checks before it reaches Postgres. A fake
# docker records its arguments and stdin, so this needs no Docker.
# tests/backup-restore.sh runs the SQL on a real Postgres.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/app-database.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok - $*"; }

mkdir "$WORK/bin"
cat >"$WORK/bin/docker" <<SH
#!/bin/sh
printf '%s\n' "\$*" >"$WORK/args"
cat >"$WORK/sql"
SH
chmod 0755 "$WORK/bin/docker"

OWNER_PW="owner-password-0123456789abcdef"
APP_PW="app-password-0123456789abcdef"
BACKUP_PW="backup-password-0123456789abcdef"
url() { echo "postgres://$1:$2@$3/$4?sslmode=require"; }

# run APP [ENV=VALUE...] [-- FLAG...]: every run also checks that no password
# reaches the output or a command line.
run() {
  local app="$1" db="${1//-/_}" env=() status=0; shift
  while [ $# -gt 0 ] && [ "$1" != -- ]; do env+=("$1"); shift; done
  [ $# -eq 0 ] || shift
  rm -f "$WORK/args" "$WORK/sql"
  env -u DOCKER_HOST PATH="$WORK/bin:$PATH" \
    MIGRATE_DATABASE_URL="$(url "${db}_owner" "$OWNER_PW" platform-db:5432 "$db")" \
    DATABASE_URL="$(url "${db}_app" "$APP_PW" platform-db:5432 "$db")" \
    BACKUP_DATABASE_URL="$(url "${db}_backup" "$BACKUP_PW" platform-db:5432 "$db")" \
    ${env[@]+"${env[@]}"} "$SCRIPT" "$@" "$app" >"$WORK/out" 2>&1 || status=$?
  if grep -qE -- '-password-0123456789' "$WORK/out"; then fail "$app: a password is in the output"; fi
  if [ -f "$WORK/args" ] && grep -qE -- '-password-0123456789' "$WORK/args"; then
    fail "$app: a password is in the docker command line"
  fi
  return "$status"
}
accepted() { run "$@" || fail "refused: $*. $(cat "$WORK/out")"; [ -s "$WORK/sql" ] || fail "no SQL sent: $*"; }
refused() { # refused REASON run-arguments...
  local reason="$1"; shift
  if run "$@"; then fail "accepted: $*"; fi
  [ ! -e "$WORK/args" ] || fail "called docker before it refused: $*"
  grep -qF -- "$reason" "$WORK/out" || fail "wrong reason for $*: $(cat "$WORK/out")"
}
sent() { grep -qF -- "$1" "$WORK/sql" || fail "the SQL lacks: $1"; }

accepted shop-api
grep -qx 'exec -i -u postgres platform-db psql .*' "$WORK/args" || fail "docker ran with: $(cat "$WORK/args")"
sent "\\set db 'shop_api'"
sent "\\set owner_pw '$OWNER_PW'"
sent "\\set app_pw '$APP_PW'"
sent "\\set backup_pw '$BACKUP_PW'"
sent "ALTER ROLE :\"app\" SET statement_timeout = '60s';"
sent "ALTER ROLE :\"app\" SET idle_in_transaction_session_timeout = '5min';"
if grep -E '^ALTER ROLE :"(owner|backup)" SET .*timeout' "$WORK/sql"; then fail "a timeout is set on the owner or backup role"; fi
pass "a valid run sends the SQL, with each password on stdin only"

for app in shop-app shop-owner shop-backup shop-api-app; do
  refused "must not end in -app, -owner or -backup" "$app"
done
accepted app
accepted myapp
accepted shop-app-api
pass "refuses names that end in -app, -owner or -backup, and only those"

# The roles of an app named pg would start with pg_, which Postgres reserves.
for app in pg pg-data postgres; do
  refused "is a name that Postgres reserves" "$app"
done
pass "refuses a name whose roles Postgres reserves"

refused "must name the same server" shop BACKUP_DATABASE_URL="$(url shop_backup "$BACKUP_PW" other-db:5432 shop)"
refused "must name the same server" shop DATABASE_URL="$(url shop_app "$APP_PW" platform-db:5433 shop)"
accepted shop DATABASE_URL="$(url shop_app "$APP_PW" platform-db shop)"
pass "refuses URLs that name different servers. A missing port means 5432"

# libpq takes these from the query, over the part of the URL that the script checks.
good="$(url shop_app "$APP_PW" platform-db:5432 shop)"
for extra in host=other-db hostaddr=10.0.0.9 port=6543 user=postgres dbname=other password=x service=other; do
  refused "in its query" shop DATABASE_URL="$good&$extra"
done
refused "name is not lowercase letters" shop DATABASE_URL="$good&%68ost=other-db"
refused "name is not lowercase letters" shop DATABASE_URL="$good&host"
refused "sslmode more than once" shop DATABASE_URL="$good&sslmode=disable"
# libpq reads past a newline in a value. The check must not stop there.
for gap in $'\n' $'\r' ' ' $'\t'; do
  refused "is not postgres://" shop DATABASE_URL="$good&application_name=a$gap&host=other-db&sslmode=disable"
done
refused "has no sslmode=require" shop DATABASE_URL="${good%\?*}?sslmode=disable"
accepted shop DATABASE_URL="$good&connection_limit=5&schema=public"
# node-postgres needs the first parameter. libpq never sees this URL.
accepted shop DATABASE_URL="${good%\?*}?uselibpqcompat=true&sslmode=require"
pass "refuses a query parameter that replaces the host, port, user, database or sslmode"

for bad in 60 1d -1 1.5s 60S 99999999s "1s'; DROP ROLE x; --"; do
  refused "--statement-timeout must be" shop -- --statement-timeout "$bad"
  refused "--idle-in-transaction-timeout must be" shop -- --idle-in-transaction-timeout "$bad"
done
accepted shop -- --statement-timeout 0 --idle-in-transaction-timeout 90s
sent "SET statement_timeout = '0';"
sent "SET idle_in_transaction_session_timeout = '90s';"
pass "refuses a bad timeout, and accepts 0 and a time with a unit"

echo "all app-database tests passed"
