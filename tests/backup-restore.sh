#!/usr/bin/env bash
# Runs the backup and drill scripts against two real Postgres servers.
#
# SRC_PORT and SCRATCH_PORT name two servers on 127.0.0.1 that accept user
# postgres with password drill (or trust). The scratch server's postgres
# database is dropped and made again, so never point it at real data.
# With BACKUP_IMAGE set, the scripts run inside that image (as in CI).
# Without it, they run from images/backup with the tools on PATH.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC_PORT="${SRC_PORT:-5432}"
SCRATCH_PORT="${SCRATCH_PORT:-5433}"
export PGUSER=postgres PGPASSWORD=drill PGHOST=127.0.0.1
SRC_DB=slipway_test_src

WORK="$(mktemp -d)"
chmod 0777 "$WORK"
HC_PID=""
cleanup() {
  [ -n "$HC_PID" ] && kill "$HC_PID" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok - $*"; }

# A Healthchecks.io stand-in: answers 200 and logs each path.
python3 -I - "$WORK" <<'PY' &
import http.server, sys, os
work = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        with open(os.path.join(work, "hc.log"), "a") as f:
            f.write(self.path + "\n")
        self.send_response(200); self.end_headers(); self.wfile.write(b"OK")
    def log_message(self, *a): pass
s = http.server.HTTPServer(("127.0.0.1", 0), H)
with open(os.path.join(work, "hc.port"), "w") as f:
    f.write(str(s.server_port))
s.serve_forever()
PY
HC_PID=$!
for _ in $(seq 1 50); do [ -s "$WORK/hc.port" ] && break; sleep 0.1; done
HC="http://127.0.0.1:$(cat "$WORK/hc.port")"

keygen() { # the image ships age-keygen, so CI needs no host install
  if [ -n "${BACKUP_IMAGE:-}" ]; then
    docker run --rm --user "$(id -u):$(id -g)" -v "$WORK:$WORK" --entrypoint age-keygen "$BACKUP_IMAGE" "$@"
  else
    age-keygen "$@"
  fi
}
keygen -o "$WORK/identity.txt" 2>/dev/null
RECIPIENT="$(keygen -y "$WORK/identity.txt")"
BUCKET="$WORK/bucket"
mkdir -p "$BUCKET"
chmod 0777 "$BUCKET"

run_script() { # run_script NAME [env...]: stdin passes through
  local name="$1"; shift
  local env=(
    APP=demo R2_BUCKET="$BUCKET" AGE_RECIPIENT="$RECIPIENT"
    RCLONE_CONFIG_R2_TYPE=local PGPASSWORD=drill PGPORT="$SCRATCH_PORT"
    HC_PING_URL="$HC/backup" HC_DRILL_URL="$HC/drill" SCRATCH=127.0.0.1
    HEALTH_FILE="$WORK/health"
    "$@"
  )
  if [ -n "${BACKUP_IMAGE:-}" ]; then
    local flags=()
    for e in "${env[@]}"; do flags+=(-e "$e"); done
    # The caller's uid, so this script can edit the files that the container writes.
    docker run --rm -i --network host --user "$(id -u):$(id -g)" -e HOME=/tmp \
      -v "$WORK:$WORK" "${flags[@]}" --entrypoint "/$name" "$BACKUP_IMAGE"
  else
    env "${env[@]}" RECEIPT_SQL="$ROOT/images/backup/receipt.sql" \
      MIGRATION_SQL="$ROOT/images/backup/migration.sql" \
      bash "$ROOT/images/backup/$name"
  fi
}

src_url="postgresql://postgres:drill@127.0.0.1:$SRC_PORT/$SRC_DB"

reset_scratch() {
  psql -p "$SCRATCH_PORT" -d template1 -qX -v ON_ERROR_STOP=1 \
    -c 'DROP DATABASE IF EXISTS postgres WITH (FORCE)' -c 'CREATE DATABASE postgres'
}

# Source data: a migrations table, a plain table, and a quoted name in its
# own schema, so the receipt's identifier quoting is exercised.
psql -p "$SRC_PORT" -d template1 -qX -v ON_ERROR_STOP=1 \
  -c "DROP DATABASE IF EXISTS $SRC_DB WITH (FORCE)" -c "CREATE DATABASE $SRC_DB"
psql "$src_url" -qX -v ON_ERROR_STOP=1 <<'SQL'
CREATE TABLE schema_migrations (id bigint PRIMARY KEY, name text NOT NULL);
INSERT INTO schema_migrations VALUES (1, 'init'), (2, 'notes'), (3, 'billing');
CREATE TABLE notes (id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, body text NOT NULL);
INSERT INTO notes (body) SELECT 'note ' || g FROM generate_series(1, 250) g;
CREATE SCHEMA billing;
CREATE TABLE billing."Invoices" (id int PRIMARY KEY, total numeric NOT NULL);
INSERT INTO billing."Invoices" SELECT g, g * 1.5 FROM generate_series(1, 7) g;
SQL

# --- The nightly backup uploads only ciphertext, with a receipt, and reports success.
: >"$WORK/hc.log"
run_script backup.sh DATABASE_URL="$src_url" </dev/null
dump="$(find "$BUCKET/demo" -name '*.dump.age' | head -n 1)"
[ -n "$dump" ] || fail "no dump uploaded"
[ "$(head -c 21 "$dump")" = "age-encryption.org/v1" ] || fail "dump is not age ciphertext"
receipt="${dump%.dump.age}.receipt.txt"
grep -qx 'migration=3' "$receipt" || fail "receipt lacks migration=3: $(cat "$receipt")"
grep -qx 'public.notes=250' "$receipt" || fail "receipt lacks notes count"
grep -qx 'billing.Invoices=7' "$receipt" || fail "receipt lacks quoted table count"
[ "$(cat "$WORK/hc.log")" = "$(printf '/backup/start\n/backup')" ] \
  || fail "backup pings were: $(tr '\n' ' ' <"$WORK/hc.log")"
[ -s "$WORK/health" ] || fail "backup did not write the health marker"
pass "backup uploads an encrypted dump and a receipt, then pings success"

# --- The drill restores the newest dump, matches the receipt exactly and pings.
reset_scratch
: >"$WORK/hc.log"
run_script drill.sh <"$WORK/identity.txt" >"$WORK/drill.out"
grep -q 'Drill passed' "$WORK/drill.out" || fail "drill did not pass"
[ "$(psql -p "$SCRATCH_PORT" -d postgres -XAt -c 'select count(*) from billing."Invoices"')" = 7 ] \
  || fail "restored data does not match"
grep -qx '/drill' "$WORK/hc.log" || fail "drill did not ping"
pass "drill restores the dump, matches the receipt and pings"

# --- A drill with the wrong identity fails and sends no ping.
reset_scratch
: >"$WORK/hc.log"
keygen -o "$WORK/other.txt" 2>/dev/null
if run_script drill.sh <"$WORK/other.txt" >/dev/null 2>&1; then
  fail "drill passed with the wrong age identity"
fi
[ ! -s "$WORK/hc.log" ] || fail "drill pinged after a failed decrypt"
pass "drill fails without the right identity and stays silent"

# drill_fails NAME: the drill must exit non-zero and send no ping.
drill_fails() {
  reset_scratch
  : >"$WORK/hc.log"
  if run_script drill.sh <"$WORK/identity.txt" >"$WORK/drill.out" 2>&1; then
    fail "drill passed: $1"
  fi
  [ ! -s "$WORK/hc.log" ] || fail "drill pinged: $1"
}

# --- A receipt whose migration differs from the restore fails the drill.
cp "$receipt" "$WORK/receipt.good"
sed -i 's/^migration=3$/migration=4/' "$receipt"
drill_fails "migration mismatch"
pass "drill fails on a migration mismatch and stays silent"

# --- A restore with fewer rows than the receipt fails the drill.
sed 's/^public.notes=250$/public.notes=251/' "$WORK/receipt.good" >"$receipt"
drill_fails "row count mismatch"
pass "drill fails when a table count differs from the receipt"
cp "$WORK/receipt.good" "$receipt"

# --- A dump whose upload time is older than the limit fails the drill.
touch -d '-3 days' "$dump" "$receipt"
drill_fails "stale dump"
grep -q 'older than' "$WORK/drill.out" || fail "stale dump gave no reason: $(cat "$WORK/drill.out")"
pass "drill fails when the newest dump is older than the age limit"

# --- A dump whose name does not match its upload time fails the drill.
touch "$dump" "$receipt"
planted="$BUCKET/demo/9999-12-31T2359Z"
cp "$dump" "$planted.dump.age"
cp "$receipt" "$planted.receipt.txt"
drill_fails "far-future name"
grep -q 'does not match its upload time' "$WORK/drill.out" || fail "planted dump gave no reason: $(cat "$WORK/drill.out")"
rm -f "$planted.dump.age" "$planted.receipt.txt"
pass "drill refuses a dump whose name does not match its upload time"

# --- Writes during the dump do not break the exact match: the receipt reads the dump's snapshot.
mkdir -p "$WORK/shim"
if [ -n "${BACKUP_IMAGE:-}" ]; then
  real_pg_dump=/usr/lib/postgresql/18/bin/pg_dump
else
  real_pg_dump="$(command -v pg_dump)"
fi
cat >"$WORK/shim/pg_dump" <<SH
#!/bin/sh
psql "$src_url" -qX -c "INSERT INTO notes (body) VALUES ('written during the dump')" >/dev/null
exec "$real_pg_dump" "\$@"
SH
chmod 0755 "$WORK/shim/pg_dump"
if [ -n "${BACKUP_IMAGE:-}" ]; then
  shim_path="$WORK/shim:/usr/local/bin:/usr/bin:/bin:/usr/lib/postgresql/18/bin"
else
  shim_path="$WORK/shim:$PATH"
fi
rm -f "$BUCKET"/demo/*
run_script backup.sh DATABASE_URL="$src_url" PATH="$shim_path" </dev/null
grep -qx 'public.notes=250' "$BUCKET"/demo/*.receipt.txt || fail "receipt saw a write made after the snapshot"
reset_scratch
run_script drill.sh <"$WORK/identity.txt" >"$WORK/drill.out" || fail "drill failed after a write during the dump: $(cat "$WORK/drill.out")"
[ "$(psql "$src_url" -XAt -c 'select count(*) from notes')" = 251 ] || fail "the shim did not write during the dump"
pass "receipt and dump share one snapshot, so a write during the dump is no false alarm"
dump="$(find "$BUCKET/demo" -name '*.dump.age' | head -n 1)"
receipt="${dump%.dump.age}.receipt.txt"

# --- A failed dump exits non-zero and pings /fail, so silence cannot hide it.
: >"$WORK/hc.log"
before="$(find "$BUCKET/demo" -type f | wc -l)"
if run_script backup.sh DATABASE_URL="postgresql://postgres:drill@127.0.0.1:$SRC_PORT/no_such_db" </dev/null 2>/dev/null; then
  fail "backup exited 0 with a broken database URL"
fi
grep -qx '/backup/fail' "$WORK/hc.log" || fail "backup did not ping /fail"
[ "$(find "$BUCKET/demo" -type f | wc -l)" = "$before" ] || fail "a failed backup uploaded files"
pass "failed backup pings /fail, exits non-zero and uploads nothing"

# --- A pg_dump that fails mid-pipe (as a version mismatch does) is not hidden by age's exit code.
mkdir -p "$WORK/failshim"
printf '#!/bin/sh\necho "pg_dump: server version mismatch" >&2\nexit 1\n' >"$WORK/failshim/pg_dump"
chmod 0755 "$WORK/failshim/pg_dump"
shim_path="$WORK/failshim:${shim_path#"$WORK/shim:"}"
: >"$WORK/hc.log"
if run_script backup.sh DATABASE_URL="$src_url" PATH="$shim_path" </dev/null 2>/dev/null; then
  fail "backup exited 0 after pg_dump failed"
fi
grep -qx '/backup/fail' "$WORK/hc.log" || fail "backup did not ping /fail after pg_dump failed"
[ "$(find "$BUCKET/demo" -type f | wc -l)" = "$before" ] || fail "an empty dump was uploaded"
pass "a failing pg_dump fails the backup even though age succeeds"

# --- An empty migrations table proves nothing, so the drill refuses it.
psql "$src_url" -qX -v ON_ERROR_STOP=1 -c 'TRUNCATE schema_migrations'
rm -f "$BUCKET"/demo/*
run_script backup.sh DATABASE_URL="$src_url" </dev/null 2>/dev/null
drill_fails "empty migrations table"
grep -q 'no migration' "$WORK/drill.out" || fail "empty migrations table gave no reason: $(cat "$WORK/drill.out")"
pass "drill refuses a dump whose migrations table is empty"

# --- An empty bucket fails the drill.
reset_scratch
: >"$WORK/hc.log"
if run_script drill.sh APP=missing <"$WORK/identity.txt" >/dev/null 2>&1; then
  fail "drill passed with no dump"
fi
[ ! -s "$WORK/hc.log" ] || fail "drill pinged with no dump"
pass "drill fails when no dump exists"

# --- The live schema version reads the configured migrations table.
psql "$src_url" -qX -v ON_ERROR_STOP=1 -c "INSERT INTO schema_migrations VALUES (7, 'seven')"
[ "$(run_script schema-version.sh DATABASE_URL="$src_url" </dev/null)" = "migration=7" ] \
  || fail "schema-version.sh did not print migration=7"
pass "schema-version.sh prints the newest applied migration"

psql -p "$SRC_PORT" -d template1 -qX -c "DROP DATABASE IF EXISTS $SRC_DB WITH (FORCE)"
echo "all backup and restore tests passed"
