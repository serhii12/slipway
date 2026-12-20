#!/usr/bin/env bash
# Tests scripts/rollback-guard.sh against crafted git histories. In every
# history a destructive migration lands after TARGET.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GUARD="$ROOT/scripts/rollback-guard.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok - $*"; }

# repo NAME: a repo with one harmless migration. TARGET is its first commit.
repo() {
  cd "$WORK" && rm -rf "$1" && mkdir -p "$1/db/migrations" && cd "$1"
  git init -q -b main
  for i in 1 2 3 4 5 6; do echo "ALTER TABLE users ADD COLUMN c$i text;" >>db/migrations/0001_init.sql; done
  commit init
  TARGET="$(git rev-parse HEAD)"
}
commit() { git add -A && git -c user.name=t -c user.email=t@example.com commit -qm "$1"; }
add() { mkdir -p "$(dirname "$1")" && printf '%s\n' "$2" >"$1"; }
guard() { TARGET="$TARGET" MIGRATIONS_DIR="${DIR:-db/migrations}" "$@" bash "$GUARD" >"$WORK/out" 2>&1; }
refused() { if guard "$@"; then fail "$NAME: allowed. $(cat "$WORK/out")"; fi; }
allowed() { guard "$@" || fail "$NAME: refused. $(cat "$WORK/out")"; }

NAME="a DROP with no contract marker"
repo drop; add db/migrations/0002_drop.sql 'ALTER TABLE users DROP COLUMN c1;'; commit drop
refused env
pass "refuses $NAME"

NAME="a marker in another case and a split statement"
repo marker; add db/migrations/0002_x.sql "$(printf -- '-- Contract: c2\nALTER TABLE users\n  ALTER COLUMN c2\n  TYPE integer USING 0;')"; commit x
refused env
pass "refuses $NAME"

NAME="a contract squashed away before HEAD"
repo squash; add db/migrations/0002_drop.sql 'DROP TABLE legacy;'; commit contract
git rm -q -r db/migrations; add db/migrations/0000_baseline.sql 'CREATE TABLE users (id int);'; commit squash
refused env
pass "refuses $NAME"

NAME="an old migration renamed and edited into a contract"
repo rename; git mv db/migrations/0001_init.sql db/migrations/0001_init_and_drop.sql
echo 'ALTER TABLE users RENAME COLUMN c1 TO c9;' >>db/migrations/0001_init_and_drop.sql; commit rename
refused env
pass "refuses $NAME"

NAME="a migrations path that does not exist at HEAD"
repo missing; add services/api/db/migrations/0002_drop.sql 'DROP TABLE legacy;'; commit drop
DIR=db/migration refused env
DIR=db/migrations refused env APP_DIR=services/web
pass "refuses $NAME"

NAME="a contract that the live database applied, even with the override"
repo applied; add db/migrations/0002_drop.sql 'DROP TABLE legacy;'; commit drop
refused env LIVE_MIGRATION=2 CONFIRM_UNAPPLIED=true
grep -q 'Fix forward' "$WORK/out" || fail "$NAME: wrong reason. $(cat "$WORK/out")"
pass "refuses $NAME"

NAME="a contract that the live database never applied"
repo unapplied; add db/migrations/0002_expand.sql 'ALTER TABLE users ADD COLUMN c7 text;'; commit expand
add db/migrations/0003_drop.sql 'ALTER TABLE users DROP COLUMN c1;'; commit contract
allowed env LIVE_MIGRATION=2
refused env
allowed env CONFIRM_UNAPPLIED=true
pass "allows $NAME, and needs the override when the live version is unknown"

NAME="harmless migrations in a monorepo app folder"
repo mono; mkdir -p services/api && git mv db services/api/db; commit move
TARGET="$(git rev-parse HEAD)"
add services/api/db/migrations/0002_add.sql 'CREATE INDEX users_c1 ON users (c1);'; commit add
DIR=db/migrations allowed env APP_DIR=services/api
pass "allows $NAME"

echo "all rollback-guard tests passed"
