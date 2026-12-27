#!/usr/bin/env bash
# Runs the shared Postgres of templates/platform, scripts/app-database.sh and
# the backup image together, as on a server: two apps share one Postgres,
# and each has its own roles, backup container, bucket and age key.
#
# Needs docker and BACKUP_IMAGE, the backup image to test. PG_IMAGE defaults
# to the Postgres image pinned in images/backup/Dockerfile. Every container,
# network and file is new for this run and is removed at the end.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
: "${BACKUP_IMAGE:?Set BACKUP_IMAGE to the backup image to test.}"
PG_IMAGE="${PG_IMAGE:-$(grep -m1 -oE 'postgres:[0-9][^ ]*@sha256:[0-9a-f]{64}' "$ROOT/images/backup/Dockerfile")}"
# The limit in the service template. The backup and the drill must fit in it.
BACKUP_MEMORY="$(awk '/^  backup:/{f=1} f&&/memory:/{print $2; exit}' "$ROOT/templates/service/config/deploy.yml")"
[ -n "$BACKUP_MEMORY" ] || { echo "No memory limit for the backup accessory in templates/service/config/deploy.yml" >&2; exit 1; }

RUN="slipway-test-$$"
NET="$RUN-net"
DB="$RUN-db"
SCRATCH="$RUN-scratch"
CLIENT="$RUN-client"
WORK="$(mktemp -d)"
chmod 0777 "$WORK"
HC_PID=""
cleanup() {
  [ -n "$HC_PID" ] && kill "$HC_PID" 2>/dev/null || true
  docker rm -f "$DB" "$SCRATCH" "$CLIENT" >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok - $*"; }

# A Healthchecks.io stand-in on the host: answers 200 and logs each path.
python3 -I - "$WORK" <<'PY' &
import http.server, sys, os
work = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        with open(os.path.join(work, "hc.log"), "a") as f:
            f.write(self.path + "\n")
        self.send_response(200); self.end_headers(); self.wfile.write(b"OK")
    def log_message(self, *a): pass
s = http.server.HTTPServer(("0.0.0.0", 0), H)
with open(os.path.join(work, "hc.port"), "w") as f:
    f.write(str(s.server_port))
s.serve_forever()
PY
HC_PID=$!
for _ in $(seq 1 50); do [ -s "$WORK/hc.port" ] && break; sleep 0.1; done
HC="http://hc:$(cat "$WORK/hc.port")"

# --- The shared Postgres, exactly as templates/platform boots it.
docker network create "$NET" >/dev/null
P="$ROOT/templates/platform"
pg_args="$(awk '/^    cmd: >-/{f=1; next} f&&/^    [a-z]/{exit} f{print}' "$P/config/deploy.yml" | tr -s ' \n' ' ')"
read -r -a pg_cmd <<<"$pg_args"
[ "${pg_cmd[0]:-}" = slipway-db-start ] || fail "cannot read the db cmd from templates/platform/config/deploy.yml"
SUPER_PW="$(openssl rand -hex 24)"
# The stock entrypoint and root, as Kamal starts it. Both are explicit so
# that the backup image, which is built on the same Postgres, can stand in.
docker run -d --name "$DB" --network "$NET" --network-alias platform-db \
  --user root -e POSTGRES_PASSWORD="$SUPER_PW" \
  -v "$P/postgres/start.sh:/usr/local/bin/slipway-db-start:ro" \
  -v "$P/postgres/pg_hba.conf:/etc/postgresql/pg_hba.conf:ro" \
  -v "$P/postgres/init.sql:/docker-entrypoint-initdb.d/10-slipway.sql:ro" \
  --entrypoint docker-entrypoint.sh "$PG_IMAGE" "${pg_cmd[@]}" >/dev/null
docker run -d --name "$SCRATCH" --network "$NET" --user root -e POSTGRES_PASSWORD=drill \
  --entrypoint docker-entrypoint.sh "$PG_IMAGE" postgres >/dev/null
# A client with psql 18 on the same network, like an app container.
docker run -d --name "$CLIENT" --network "$NET" --entrypoint sleep "$BACKUP_IMAGE" infinity >/dev/null
for _ in $(seq 1 90); do
  docker exec "$CLIENT" pg_isready -q -h platform-db && docker exec "$CLIENT" pg_isready -q -h "$SCRATCH" && break
  sleep 1
done
docker exec "$CLIENT" pg_isready -q -h platform-db || { docker logs "$DB"; fail "the shared Postgres never started"; }

pw() { openssl rand -hex 24; }
url() { echo "postgres://$1:$2@platform-db:5432/$3?sslmode=require"; }
declare -A PW
for app in alpha beta; do
  for role in owner app backup; do PW[$app.$role]="$(pw)"; done
done
provision() { # provision APP [env overrides...] [TIMEOUTS="flags"]
  local app="$1" flags=() e; shift
  for e in "$@"; do case "$e" in TIMEOUTS=*) read -r -a flags <<<"${e#*=}" ;; esac; done
  env MIGRATE_DATABASE_URL="$(url "${app}_owner" "${PW[$app.owner]}" "$app")" \
      DATABASE_URL="$(url "${app}_app" "${PW[$app.app]}" "$app")" \
      BACKUP_DATABASE_URL="$(url "${app}_backup" "${PW[$app.backup]}" "$app")" \
      "$@" "$ROOT/scripts/app-database.sh" --container "$DB" ${flags[@]+"${flags[@]}"} "$app"
}
# q ROLE APP DB [psql args...]: runs psql over TCP with TLS as ROLE of APP.
q() {
  local role="$1" app="$2" db="$3"; shift 3
  docker exec -i "$CLIENT" psql "$(url "${app}_$role" "${PW[$app.$role]}" "$db")" -XAtq -v ON_ERROR_STOP=1 "$@"
}
can_connect() { q "$@" -c 'select 1' >/dev/null 2>&1; }

provision alpha >/dev/null
provision beta >/dev/null
provision alpha >/dev/null || fail "a second run of app-database.sh failed"
pass "app-database.sh sets up two apps on one Postgres, and a second run changes nothing"

# --- The timeouts bind the serving role only.
settings() { q "$1" alpha alpha -c "select current_setting('statement_timeout') || ' ' || current_setting('idle_in_transaction_session_timeout')"; }
[ "$(settings app)" = "1min 5min" ] || fail "alpha_app runs with the timeouts $(settings app)"
for role in owner backup; do
  [ "$(settings "$role")" = "0 0" ] || fail "alpha_$role runs with the timeouts $(settings "$role")"
done
provision alpha TIMEOUTS="--statement-timeout 0 --idle-in-transaction-timeout 90s" >/dev/null
[ "$(settings app)" = "0 90s" ] || fail "the timeout flags gave $(settings app)"
provision alpha >/dev/null
pass "the app role has both timeouts, the owner and backup roles have none, and 0 turns one off"

# --- A role that exists for another purpose stops the script before any change.
super() { docker exec -u postgres "$DB" psql -X -At -q -v ON_ERROR_STOP=1 -d postgres "$@"; }
for role in owner app backup; do PW[gamma.$role]="$(pw)"; PW[delta.$role]="$(pw)"; done
gamma_pw="$(pw)"
super -c "CREATE ROLE gamma LOGIN PASSWORD '$gamma_pw'" -c 'CREATE DATABASE gamma OWNER gamma' -c 'CREATE ROLE delta_app NOLOGIN'
# What an earlier version left behind: the group of another app that can log in.
# One still has its member, one still has its database.
for role in owner app backup; do PW[epsilon.$role]="$(pw)"; PW[zeta.$role]="$(pw)"; done
super -c 'CREATE ROLE epsilon_app LOGIN' -c 'CREATE ROLE epsilon_app_owner LOGIN' -c 'GRANT epsilon_app TO epsilon_app_owner' \
  -c 'CREATE ROLE zeta_app LOGIN' -c 'CREATE DATABASE zeta_app'
gamma_login() { docker exec "$CLIENT" psql "$(url gamma "$gamma_pw" gamma)" -Xc 'select 1' >/dev/null 2>&1; }
gamma_login || fail "the role gamma cannot log in before the test"
for app in gamma delta epsilon zeta; do
  if provision "$app" >"$WORK/provision.out" 2>&1; then fail "app-database.sh took over a role of another app for $app"; fi
  grep -q 'exists with another purpose' "$WORK/provision.out" || fail "wrong reason for $app: $(cat "$WORK/provision.out")"
done
gamma_login || fail "a refused run took the login away from the role gamma"
[ "$(super -c "select string_agg(rolname || ' ' || rolcanlogin, ',' order by rolname) from pg_roles where rolname ~ '^(gamma|delta|epsilon|zeta)'")" = "delta_app false,epsilon_app true,epsilon_app_owner true,gamma true,zeta_app true" ] \
  || fail "a refused run changed or made roles"
[ -z "$(super -c "select rolname from pg_authid where rolname ~ '^(epsilon|zeta)' and rolpassword is not null")" ] \
  || fail "a refused run set a password on the group role of another app"
super -c 'DROP DATABASE gamma' -c 'DROP DATABASE zeta_app' -c 'DROP ROLE gamma, delta_app, epsilon_app_owner, epsilon_app, zeta_app'
pass "app-database.sh refuses a group role that can log in, a login role that cannot, and a login role that is the group of another app. It changes nothing"

# --- Each role reaches its own database and no other.
for app in alpha beta; do
  other=beta; [ "$app" = beta ] && other=alpha
  for role in owner app backup; do
    can_connect "$role" "$app" "$app" || fail "${app}_$role cannot connect to $app"
    ! can_connect "$role" "$app" "$other" || fail "${app}_$role connected to $other"
    ! can_connect "$role" "$app" postgres || fail "${app}_$role connected to postgres"
  done
done
pass "each role of an app connects to its own database only, never to the other app's or to postgres"

# The connection must not fall back to plain text.
if docker exec "$CLIENT" psql "postgres://alpha_app:${PW[alpha.app]}@platform-db:5432/alpha?sslmode=disable" -Xc 'select 1' >/dev/null 2>&1; then
  fail "a connection without TLS was accepted"
fi
[ "$(q app alpha alpha -c 'select ssl from pg_stat_ssl where pid = pg_backend_pid()')" = t ] || fail "the app connection is not on TLS"
pass "the shared Postgres refuses a connection without TLS"

if docker exec "$CLIENT" psql "postgres://postgres:$SUPER_PW@platform-db:5432/postgres?sslmode=require" -Xc 'select 1' >/dev/null 2>&1; then
  fail "the superuser logged in over the network"
fi
pass "the superuser cannot log in over the network, even with the right password"

# --- Schema as the owner, then the app's limits. notes has row-level security
# that the app cannot see past, so the backup must still dump every row.
q owner alpha alpha <<'SQL'
CREATE TABLE schema_migrations (id bigint PRIMARY KEY, name text NOT NULL);
INSERT INTO schema_migrations VALUES (1, 'init'), (2, 'notes'), (3, 'billing');
CREATE TABLE notes (id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, tenant text NOT NULL, body text NOT NULL);
INSERT INTO notes (tenant, body) SELECT CASE WHEN g % 2 = 0 THEN 'a' ELSE 'b' END, 'note ' || g FROM generate_series(1, 250) g;
ALTER TABLE notes ENABLE ROW LEVEL SECURITY;
ALTER TABLE notes FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_a ON notes USING (tenant = 'a');
CREATE SCHEMA billing;
CREATE TABLE billing."Invoices" (id int PRIMARY KEY, total numeric NOT NULL);
INSERT INTO billing."Invoices" SELECT g, g * 1.5 FROM generate_series(1, 7) g;
SQL
q owner beta beta <<'SQL'
CREATE TABLE schema_migrations (id bigint PRIMARY KEY);
INSERT INTO schema_migrations VALUES (1);
CREATE TABLE beta_secrets (id int PRIMARY KEY, value text NOT NULL);
INSERT INTO beta_secrets VALUES (1, 'only beta may read this');
SQL

q app alpha alpha -c "insert into billing.\"Invoices\" values (100, 1)" -c "delete from billing.\"Invoices\" where id = 100" \
  || fail "the app role cannot write to the owner's tables"
! q app alpha alpha -c 'create table app_made (id int)' 2>/dev/null || fail "the app role created a table"
! q app alpha alpha -c 'alter table notes disable row level security' 2>/dev/null || fail "the app role turned row-level security off"
[ "$(q app alpha alpha -c 'select count(*) from notes')" = 125 ] || fail "row-level security does not bind the app role"
[ "$(q app alpha alpha -c 'select rolsuper::text || rolbypassrls::text from pg_roles where rolname = current_user')" = falsefalse ] \
  || fail "the app role is a superuser or has BYPASSRLS"
pass "the app role can change rows only: no DDL, no superuser, and row-level security binds it"

! q backup alpha alpha -c "set default_transaction_read_only = off" -c "insert into schema_migrations values (99, 'x')" 2>/dev/null \
  || fail "the backup role wrote a row"
! q backup alpha alpha -c 'select rolpassword from pg_authid' 2>/dev/null || fail "the backup role read pg_authid"
[ "$(q backup alpha alpha -c 'select count(*) from notes')" = 250 ] || fail "the backup role does not see every row"
pass "the backup role reads every row of its own database and can write nothing"

# --- A rotated password replaces the old one.
old="${PW[beta.app]}"
PW[beta.app]="$(pw)"
provision beta >/dev/null
can_connect app beta beta || fail "the new beta_app password does not work"
if docker exec "$CLIENT" psql "$(url beta_app "$old" beta)" -Xc 'select 1' >/dev/null 2>&1; then
  fail "the old beta_app password still works"
fi
pass "a second run with a new password rotates it, and the old one stops working"

# --- app-database.sh refuses URLs that would set up the wrong thing.
refused() { # refused REASON ENV=VALUE...
  local reason="$1"; shift
  if provision alpha "$@" >/dev/null 2>&1; then fail "app-database.sh accepted $reason"; fi
}
refused "another app's role" DATABASE_URL="$(url beta_app "${PW[beta.app]}" alpha)"
refused "another app's database" DATABASE_URL="$(url alpha_app "${PW[alpha.app]}" beta)"
refused "a URL without sslmode=require" DATABASE_URL="postgres://alpha_app:${PW[alpha.app]}@platform-db:5432/alpha"
refused "a short password" DATABASE_URL="$(url alpha_app short alpha)"
refused "the same password twice" DATABASE_URL="$(url alpha_app "${PW[alpha.owner]}" alpha)"
pass "app-database.sh refuses another app's role or database, no TLS, a short password and a shared password"

# --- Backups: each app has its own age key and bucket.
keygen() { docker run --rm --user "$(id -u):$(id -g)" -v "$WORK:$WORK" --entrypoint age-keygen "$BACKUP_IMAGE" "$@"; }
for app in alpha beta; do
  keygen -o "$WORK/$app.key" 2>/dev/null
  mkdir -p "$WORK/bucket-$app"
  chmod 0777 "$WORK/bucket-$app"
done
declare -A RECIPIENT
for app in alpha beta; do RECIPIENT[$app]="$(keygen -y "$WORK/$app.key")"; done

# in_backup APP SCRIPT [env...]: runs SCRIPT of the backup image as APP's
# backup container, with the memory limit of the template. stdin passes through.
in_backup() {
  local app="$1" script="$2"; shift 2
  local env=(
    APP="$app" R2_BUCKET="$WORK/bucket-$app" AGE_RECIPIENT="${RECIPIENT[$app]}"
    DATABASE_URL="$(url "${app}_backup" "${PW[$app.backup]}" "$app")"
    RCLONE_CONFIG_R2_TYPE=local HC_PING_URL="$HC/backup" HC_DRILL_URL="$HC/drill"
    SCRATCH="$SCRATCH" PGPASSWORD=drill HEALTH_FILE="$WORK/health"
    BACKUP_JITTER_SECONDS=0
    "$@"
  )
  local flags=()
  for e in "${env[@]}"; do flags+=(-e "$e"); done
  # The caller's uid, so this script can edit the files that the container writes.
  docker run --rm -i --network "$NET" --add-host hc:host-gateway \
    --memory "$BACKUP_MEMORY" --memory-swap "$BACKUP_MEMORY" \
    --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$WORK:$WORK" "${flags[@]}" \
    --entrypoint "/$script" "$BACKUP_IMAGE"
}
reset_scratch() {
  docker exec "$SCRATCH" psql -U postgres -d template1 -qX -v ON_ERROR_STOP=1 \
    -c 'DROP DATABASE IF EXISTS postgres WITH (FORCE)' -c 'CREATE DATABASE postgres'
}
scratch() { docker exec "$SCRATCH" psql -U postgres -d postgres -XAt "$@"; }

: >"$WORK/hc.log"
in_backup alpha backup.sh </dev/null
dump="$(find "$WORK/bucket-alpha/alpha" -name '*.dump.age' | head -n 1)"
[ -n "$dump" ] || fail "no dump uploaded"
[ "$(head -c 21 "$dump")" = "age-encryption.org/v1" ] || fail "dump is not age ciphertext"
receipt="${dump%.dump.age}.receipt.txt"
grep -qx 'migration=3' "$receipt" || fail "receipt lacks migration=3: $(cat "$receipt")"
grep -qx 'public.notes=250' "$receipt" || fail "receipt does not count the rows that row-level security hides"
grep -qx 'billing.Invoices=7' "$receipt" || fail "receipt lacks quoted table count"
[ "$(cat "$WORK/hc.log")" = "$(printf '/backup/start\n/backup')" ] \
  || fail "backup pings were: $(tr '\n' ' ' <"$WORK/hc.log")"
[ -s "$WORK/health" ] || fail "backup did not write the health marker"
pass "backup as the read-only role uploads an encrypted dump and a receipt within $BACKUP_MEMORY, then pings success"

reset_scratch
: >"$WORK/hc.log"
in_backup alpha drill.sh <"$WORK/alpha.key" >"$WORK/drill.out"
grep -q 'Drill passed' "$WORK/drill.out" || fail "drill did not pass"
[ "$(scratch -c 'select count(*) from billing."Invoices"')" = 7 ] || fail "restored data does not match"
[ "$(scratch -c 'select count(*) from notes')" = 250 ] || fail "the restore lost rows that row-level security hides"
grep -qx '/drill' "$WORK/hc.log" || fail "drill did not ping"
pass "drill restores the dump within $BACKUP_MEMORY, matches the receipt and pings"

# --- App isolation in the backups.
[ "$(scratch -c "select count(*) from pg_tables where tablename = 'beta_secrets'")" = 0 ] \
  || fail "alpha's dump holds a table of beta"
: >"$WORK/hc.log"
if in_backup alpha backup.sh DATABASE_URL="$(url alpha_backup "${PW[alpha.backup]}" beta)" R2_BUCKET="$WORK/bucket-alpha" </dev/null 2>/dev/null; then
  fail "alpha's backup role dumped beta"
fi
grep -qx '/backup/fail' "$WORK/hc.log" || fail "a refused dump of beta did not ping /fail"
[ -z "$(find "$WORK/bucket-alpha" -newer "$receipt" -type f)" ] || fail "a refused dump of beta uploaded files"
in_backup beta backup.sh </dev/null
reset_scratch
: >"$WORK/hc.log"
if in_backup beta drill.sh <"$WORK/alpha.key" >/dev/null 2>&1; then
  fail "alpha's age key opened beta's dump"
fi
[ ! -s "$WORK/hc.log" ] || fail "a drill with the wrong app's key pinged"
reset_scratch
in_backup beta drill.sh <"$WORK/beta.key" >/dev/null || fail "beta's own drill failed"
[ "$(scratch -c 'select count(*) from beta_secrets')" = 1 ] || fail "beta's dump lacks its own table"
[ "$(scratch -c "select count(*) from pg_tables where tablename = 'notes'")" = 0 ] || fail "beta's dump holds a table of alpha"
pass "alpha's backup role cannot dump beta, alpha's key cannot open beta's dump, and each dump holds one app"

# drill_fails NAME: the drill must exit non-zero and send no ping.
drill_fails() {
  reset_scratch
  : >"$WORK/hc.log"
  if in_backup alpha drill.sh <"$WORK/alpha.key" >"$WORK/drill.out" 2>&1; then
    fail "drill passed: $1"
  fi
  [ ! -s "$WORK/hc.log" ] || fail "drill pinged: $1"
}

reset_scratch
: >"$WORK/hc.log"
keygen -o "$WORK/other.key" 2>/dev/null
if in_backup alpha drill.sh <"$WORK/other.key" >/dev/null 2>&1; then
  fail "drill passed with the wrong age identity"
fi
[ ! -s "$WORK/hc.log" ] || fail "drill pinged after a failed decrypt"
pass "drill fails without the right identity and stays silent"

cp "$receipt" "$WORK/receipt.good"
sed 's/^migration=3$/migration=4/' "$WORK/receipt.good" >"$receipt"
drill_fails "migration mismatch"
pass "drill fails on a migration mismatch and stays silent"

sed 's/^public.notes=250$/public.notes=251/' "$WORK/receipt.good" >"$receipt"
drill_fails "row count mismatch"
pass "drill fails when a table count differs from the receipt"
cp "$WORK/receipt.good" "$receipt"

# In a container: touch on macOS reads no relative time, and Docker Desktop can
# show a container the old time for a moment after a change on the host.
set_mtime() { docker run --rm --user "$(id -u):$(id -g)" -v "$WORK:$WORK" --entrypoint touch "$BACKUP_IMAGE" -d "$1" "$dump" "$receipt"; }
set_mtime '-3 days'
drill_fails "stale dump"
grep -q 'older than' "$WORK/drill.out" || fail "stale dump gave no reason: $(cat "$WORK/drill.out")"
pass "drill fails when the newest dump is older than the age limit"

set_mtime now
planted="$WORK/bucket-alpha/alpha/9999-12-31T2359Z"
cp "$dump" "$planted.dump.age"
cp "$receipt" "$planted.receipt.txt"
drill_fails "far-future name"
grep -q 'does not match its upload time' "$WORK/drill.out" || fail "planted dump gave no reason: $(cat "$WORK/drill.out")"
rm -f "$planted.dump.age" "$planted.receipt.txt"
pass "drill refuses a dump whose name does not match its upload time"

# --- Writes during the dump do not break the exact match: the receipt reads
# the dump's snapshot. The shim writes as the owner, the way the app would.
mkdir -p "$WORK/shim"
cat >"$WORK/shim/pg_dump" <<SH
#!/bin/sh
psql "$(url alpha_owner "${PW[alpha.owner]}" alpha)" -qX -c "INSERT INTO notes (tenant, body) VALUES ('a', 'written during the dump')" >/dev/null
exec /usr/lib/postgresql/18/bin/pg_dump "\$@"
SH
chmod 0755 "$WORK/shim/pg_dump"
shim_path="$WORK/shim:/usr/local/bin:/usr/bin:/bin:/usr/lib/postgresql/18/bin"
rm -f "$WORK"/bucket-alpha/alpha/*
in_backup alpha backup.sh PATH="$shim_path" </dev/null
grep -qx 'public.notes=250' "$WORK"/bucket-alpha/alpha/*.receipt.txt || fail "receipt saw a write made after the snapshot"
reset_scratch
in_backup alpha drill.sh <"$WORK/alpha.key" >"$WORK/drill.out" || fail "drill failed after a write during the dump: $(cat "$WORK/drill.out")"
[ "$(q backup alpha alpha -c 'select count(*) from notes')" = 251 ] || fail "the shim did not write during the dump"
pass "receipt and dump share one snapshot, so a write during the dump is no false alarm"

: >"$WORK/hc.log"
before="$(find "$WORK/bucket-alpha" -type f | wc -l)"
if in_backup alpha backup.sh DATABASE_URL="$(url alpha_backup wrong-password-000000000000 alpha)" </dev/null 2>/dev/null; then
  fail "backup exited 0 with a wrong password"
fi
grep -qx '/backup/fail' "$WORK/hc.log" || fail "backup did not ping /fail"
[ "$(find "$WORK/bucket-alpha" -type f | wc -l)" = "$before" ] || fail "a failed backup uploaded files"
pass "failed backup pings /fail, exits non-zero and uploads nothing"

# --- The start delay is the same each night, and comes before the start ping.
mkdir -p "$WORK/sleepshim"
cat >"$WORK/sleepshim/sleep" <<SH
#!/bin/sh
cat "$WORK/hc.log" >"$WORK/pings-at-sleep"
echo "\$1" >>"$WORK/slept"
SH
chmod 0755 "$WORK/sleepshim/sleep"
sum="$(printf alpha | cksum)"
for jitter in 1800 1800 oops 90000 7201; do
  rm -f "$WORK"/bucket-alpha/alpha/* "$WORK/slept"
  : >"$WORK/hc.log"
  in_backup alpha backup.sh PATH="$WORK/sleepshim:${shim_path#"$WORK/shim:"}" BACKUP_JITTER_SECONDS="$jitter" </dev/null >"$WORK/jitter.out" 2>&1 \
    || fail "backup failed with BACKUP_JITTER_SECONDS=$jitter: $(tail -n 8 "$WORK/jitter.out")"
  [ "$(cat "$WORK/slept")" = "$(( ${sum%% *} % 1800 ))" ] || fail "backup slept $(cat "$WORK/slept") s with BACKUP_JITTER_SECONDS=$jitter"
  [ ! -s "$WORK/pings-at-sleep" ] || fail "backup pinged before its start delay"
done
before="$(find "$WORK/bucket-alpha" -type f | wc -l)"
pass "the start delay comes from the app name, and a bad or too long value falls back to the default"

# A pg_dump that fails mid-pipe (as a version mismatch does) is not hidden by age's exit code.
mkdir -p "$WORK/failshim"
printf '#!/bin/sh\necho "pg_dump: server version mismatch" >&2\nexit 1\n' >"$WORK/failshim/pg_dump"
chmod 0755 "$WORK/failshim/pg_dump"
: >"$WORK/hc.log"
if in_backup alpha backup.sh PATH="$WORK/failshim:${shim_path#"$WORK/shim:"}" </dev/null 2>/dev/null; then
  fail "backup exited 0 after pg_dump failed"
fi
grep -qx '/backup/fail' "$WORK/hc.log" || fail "backup did not ping /fail after pg_dump failed"
[ "$(find "$WORK/bucket-alpha" -type f | wc -l)" = "$before" ] || fail "an empty dump was uploaded"
pass "a failing pg_dump fails the backup even though age succeeds"

# --- The live schema version, as the rollback guard reads it, through the read-only role.
q owner alpha alpha -c "INSERT INTO schema_migrations VALUES (7, 'seven')"
[ "$(in_backup alpha schema-version.sh </dev/null)" = "migration=7" ] \
  || fail "schema-version.sh did not print migration=7"
pass "schema-version.sh prints the newest applied migration through the backup role"

q owner alpha alpha -c 'TRUNCATE schema_migrations'
rm -f "$WORK"/bucket-alpha/alpha/*
in_backup alpha backup.sh </dev/null 2>/dev/null
drill_fails "empty migrations table"
grep -q 'no migration' "$WORK/drill.out" || fail "empty migrations table gave no reason: $(cat "$WORK/drill.out")"
pass "drill refuses a dump whose migrations table is empty"

reset_scratch
: >"$WORK/hc.log"
if in_backup alpha drill.sh APP=missing <"$WORK/alpha.key" >/dev/null 2>&1; then
  fail "drill passed with no dump"
fi
[ ! -s "$WORK/hc.log" ] || fail "drill pinged with no dump"
pass "drill fails when no dump exists"

echo "all backup and restore tests passed"
