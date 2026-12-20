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

fetch() {
  curl -fsS -m 20 --retry 3 "https://www.cloudflare.com/$1/" | grep -v '^$'
}

v4="$(fetch ips-v4)"
v6="$(fetch ips-v6)"
# An empty list would close the web ports for every visitor.
if [ -z "$v4" ] || [ -z "$v6" ]; then
  echo "Cloudflare returned an empty IP list. Nothing written." >&2
  exit 1
fi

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
