#!/usr/bin/env bash
# Restores the newest dump into the scratch server named by SCRATCH and
# compares it with the stored receipt. Reads the age identity from stdin.
set -euo pipefail

: "${APP:?}" "${R2_BUCKET:?}" "${SCRATCH:?}" "${HC_DRILL_URL:?}" "${PGPASSWORD:?}"
RECEIPT_SQL="${RECEIPT_SQL:-/receipt.sql}"
MIGRATIONS_SCHEMA="${MIGRATIONS_SCHEMA:-public}"
MIGRATIONS_TABLE="${MIGRATIONS_TABLE:-schema_migrations}"
MIGRATIONS_COLUMN="${MIGRATIONS_COLUMN:-id}"
# Nightly at 03:00 UTC plus a fixed delay per app, so a healthy bucket always has a dump younger than this.
MAX_DUMP_AGE_HOURS="${MAX_DUMP_AGE_HOURS:-26}"
# A dump is named when it starts and stored when it ends.
MAX_DUMP_DURATION_HOURS="${MAX_DUMP_DURATION_HOURS:-6}"

die() { echo "Drill failed for $APP: $*" >&2; exit 1; }

IDENTITY="$(cat)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# TCP check: the entrypoint's first, socket-only server never counts as ready.
for _ in $(seq 1 60); do
  pg_isready -h "$SCRATCH" -U postgres >/dev/null 2>&1 && break
  sleep 1
done
pg_isready -h "$SCRATCH" -U postgres >/dev/null

# The server sets LastModified when an upload ends. The uploader can choose
# the object name and rclone's mtime metadata, but not this time.
listing="$(rclone lsf --use-server-modtime --format tp --time-format unix \
  --include '*.dump.age' "r2:$R2_BUCKET/$APP/")"
[ -n "$listing" ] || die "no dump under r2:$R2_BUCKET/$APP/."
newest="$(sort -t';' -k1,1n <<<"$listing" | tail -n 1)"
uploaded="${newest%%;*}"
name="${newest#*;}"
KEY="${name%.dump.age}"
[[ "$uploaded" =~ ^[0-9]+$ ]] || die "no upload time for $name."
now="$(date -u +%s)"
uploaded_utc="$(date -u -d "@$uploaded" +%Y-%m-%dT%H:%MZ)"

if (( now - uploaded > MAX_DUMP_AGE_HOURS * 3600 )); then
  die "the newest dump, $name, was uploaded at $uploaded_utc. That is older than $MAX_DUMP_AGE_HOURS hours. The nightly backup is not running."
fi
[[ "$KEY" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2})T([0-9]{2})([0-9]{2})Z$ ]] \
  || die "$name does not have the name that backup.sh gives a dump."
stamped="$(date -u -d "${BASH_REMATCH[1]} ${BASH_REMATCH[2]}:${BASH_REMATCH[3]}" +%s)" \
  || die "$name has no valid date."
if (( stamped > uploaded + 600 || uploaded - stamped > MAX_DUMP_DURATION_HOURS * 3600 )); then
  die "the name of $name does not match its upload time, $uploaded_utc. Something other than backup.sh wrote or renamed it."
fi
echo "Restoring $APP/$KEY (uploaded $uploaded_utc)"

# The dump was written through a pipe, so it restores in order (no -j).
# The identity goes through a pipe and never reaches a disk.
# Not --single-transaction: it locks every table and index until it commits,
# and a large schema runs out of the lock table. docs/restore.md restores the
# same way, so a drill that passes says the real restore will too.
rclone cat "r2:$R2_BUCKET/$APP/$KEY.dump.age" \
  | age -d -i <(printf '%s\n' "$IDENTITY") \
  | pg_restore -h "$SCRATCH" -U postgres -d postgres --exit-on-error --no-owner --no-privileges

psql -h "$SCRATCH" -U postgres -d postgres -X -At -v ON_ERROR_STOP=1 \
  -v mschema="$MIGRATIONS_SCHEMA" -v mtable="$MIGRATIONS_TABLE" -v mcol="$MIGRATIONS_COLUMN" \
  -f "$RECEIPT_SQL" >"$WORK/restored.txt"
rclone cat "r2:$R2_BUCKET/$APP/$KEY.receipt.txt" >"$WORK/expected.txt"

grep -q '^migration=.' "$WORK/expected.txt" \
  || die "the receipt of $KEY has no migration. A dump with an empty migrations table proves nothing."
# backup.sh takes the receipt in the dump's own snapshot, so any difference is a real fault.
if ! diff -u "$WORK/expected.txt" "$WORK/restored.txt"; then
  die "the restored database does not match the receipt of $KEY. This backup is not proven."
fi

curl -fsS -m 10 --retry 3 "$HC_DRILL_URL" >/dev/null
echo "Drill passed for $APP/$KEY"
