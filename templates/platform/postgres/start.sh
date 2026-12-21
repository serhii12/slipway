#!/usr/bin/env bash
# Runs as root in platform-db, then hands over to the stock entrypoint.
# On the first boot it makes a self-signed server certificate on the data
# volume. Clients use sslmode=require, which encrypts but checks no
# certificate, so no CA must reach the apps and the key never leaves the server.
set -euo pipefail

dir=/var/lib/postgresql/tls
if [ ! -s "$dir/server.key" ] || [ ! -s "$dir/server.crt" ]; then
  install -d -m 0700 -o postgres -g postgres "$dir"
  # umask first, so the key is never readable by others, not even for a moment.
  (
    umask 077
    openssl req -new -x509 -nodes -days 3650 -subj "/CN=platform-db" \
      -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
      -keyout "$dir/server.key" -out "$dir/server.crt" 2>/dev/null
  )
  chown postgres:postgres "$dir/server.key" "$dir/server.crt"
  echo "slipway-db-start: made a new TLS certificate in $dir" >&2
fi

exec docker-entrypoint.sh "$@"
