#!/usr/bin/env bash
# Runs nightly inside the backup accessory: dump, encrypt, upload with a receipt.
set -euo pipefail

: "${APP:?}" "${DATABASE_URL:?}" "${AGE_RECIPIENT:?}" "${R2_BUCKET:?}" "${HC_PING_URL:?}"
RECEIPT_SQL="${RECEIPT_SQL:-/receipt.sql}"
MIGRATIONS_SCHEMA="${MIGRATIONS_SCHEMA:-public}"
MIGRATIONS_TABLE="${MIGRATIONS_TABLE:-schema_migrations}"
MIGRATIONS_COLUMN="${MIGRATIONS_COLUMN:-id}"
HEALTH_FILE="${HEALTH_FILE:-/tmp/slipway-last-backup}"

# A write to a dead psql must fail this run with a /fail ping, not kill it silently.
trap '' PIPE

# A failed ping must never fail the backup. A missing success ping is the alarm.
hc() { curl -fsS -m 10 --retry 3 "${HC_PING_URL}$1" >/dev/null || true; }

# The receipt and the dump read one exported snapshot. Then the drill can
# demand an exact match, and writes during the dump cause no false alarm.
dump_with_receipt() {
  local snap line ended=false pid in out
  coproc SNAP { psql "$DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 \
    -v mschema="$MIGRATIONS_SCHEMA" -v mtable="$MIGRATIONS_TABLE" -v mcol="$MIGRATIONS_COLUMN"; }
  pid="$SNAP_PID" in="${SNAP[1]}" out="${SNAP[0]}"
  printf '%s\n' 'BEGIN ISOLATION LEVEL REPEATABLE READ, READ ONLY;' 'SELECT pg_export_snapshot();' >&"$in" || return 1
  read -r -t 60 snap <&"$out" || return 1
  [[ "$snap" =~ ^[0-9A-F-]+$ ]] || return 1

  pg_dump -Fc --snapshot="$snap" "$DATABASE_URL" | age -r "$AGE_RECIPIENT" >"$WORK/db.dump.age" || return 1

  printf '%s\n' "\\i '$RECEIPT_SQL'" '\echo __slipway_receipt_end__' 'COMMIT;' >&"$in" || return 1
  : >"$WORK/receipt.txt"
  while read -r -t 3600 line <&"$out"; do
    if [ "$line" = __slipway_receipt_end__ ]; then ended=true; break; fi
    printf '%s\n' "$line" >>"$WORK/receipt.txt"
  done
  exec {in}>&-
  wait "$pid" || return 1
  $ended || return 1
  if grep -qx 'migration=' "$WORK/receipt.txt"; then
    echo "Warning: $MIGRATIONS_SCHEMA.$MIGRATIONS_TABLE is empty. The drill refuses this dump until a migration has run." >&2
  fi
}

hc /start
STAMP="$(date -u +%Y-%m-%dT%H%MZ)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if dump_with_receipt \
  && rclone copyto "$WORK/db.dump.age" "r2:$R2_BUCKET/$APP/$STAMP.dump.age" \
  && rclone copyto "$WORK/receipt.txt" "r2:$R2_BUCKET/$APP/$STAMP.receipt.txt"; then
  date -u +%s >"$HEALTH_FILE" || true
  hc ""
else
  hc /fail
  exit 1
fi
