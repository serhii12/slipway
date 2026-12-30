#!/usr/bin/env bash
# Usage: refresh-cloudflare-ips.sh [--check] [FILE]
#
# Writes Cloudflare's published IP ranges to FILE as a tfvars JSON file.
# The firewall lets only these ranges reach ports 80 and 443.
# With --check, it changes nothing and exits 1 when FILE is out of date.
set -euo pipefail

check=false
if [ "${1:-}" = "--check" ]; then
  check=true
  shift
fi
file="${1:-infra/envs/prod/cloudflare-ips.auto.tfvars.json}"

# A proxy or an error page can answer with status 200 and any text. An empty or
# wrong list would close the web ports for every visitor. A shorter one passes,
# because a person reads that diff. infra.yml has the same patterns, because an
# infra repo runs that workflow without this file.
ipv4='^((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\.){3}(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])/(3[0-2]|[12]?[0-9])$'
ipv6='^(([0-9a-f]{1,4}:){7}[0-9a-f]{1,4}|([0-9a-f]{1,4}(:[0-9a-f]{1,4}){0,6})?::([0-9a-f]{1,4}(:[0-9a-f]{1,4}){0,6})?)/(12[0-8]|1[01][0-9]|[1-9]?[0-9])$'
# The pattern bounds each side of :: alone. An address with :: has 7 groups at
# most, because :: stands for one group at least.
too_long() { awk -F/ '$1 ~ /::/ && gsub(/[0-9a-fA-F]+/, "&", $1) > 7 { found = 1 } END { exit !found }'; }
fetch() { # fetch LIST PATTERN
  local text
  if ! text="$(curl -fsS -m 20 --retry 3 "https://www.cloudflare.com/$1/")" \
    || ! text="$(grep '[^[:space:]]' <<<"$text")" || grep -qviE "$2" <<<"$text" || too_long <<<"$text"; then
    echo "Cloudflare's list $1 failed to download, is empty or has a line that is not an IP range of its kind. Nothing written." >&2
    exit 1
  fi
  printf '%s\n' "$text"
}

v4="$(fetch ips-v4 "$ipv4")"
v6="$(fetch ips-v6 "$ipv6")"

new="$(jq -n --arg v4 "$v4" --arg v6 "$v6" \
  '{cloudflare_ips: {ipv4: ($v4 | split("\n")), ipv6: ($v6 | split("\n"))}}')"

if $check; then
  if [ -f "$file" ] && [ "$(jq -S . "$file")" = "$(jq -S . <<<"$new")" ]; then
    echo "Cloudflare IP ranges are current."
    exit 0
  fi
  echo "Cloudflare IP ranges changed. Run scripts/refresh-cloudflare-ips.sh and apply." >&2
  exit 1
fi

printf '%s\n' "$new" >"$file"
echo "Wrote $file"
