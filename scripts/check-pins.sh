#!/usr/bin/env bash
# Usage: check-pins.sh
#
# Dependabot moves one copy of each pin. This fails when another copy
# differs, or when an action is not pinned to a full SHA with a version comment.
#   Postgres image   images/backup/Dockerfile is the source of truth.
#   syft             deploy.yml is the source of truth.
#   OpenTofu         the infra.yml default is the source of truth.
#   Each action      every use of one action names the same SHA.
set -euo pipefail

[ "${BASH_VERSINFO[0]}" -ge 4 ] || { echo "check-pins: needs bash 4 or newer, this is $BASH_VERSION. On macOS, run: brew install bash" >&2; exit 2; }

cd "$(dirname "$0")/.."
bad=0
err() { echo "check-pins: $*" >&2; bad=1; }

mapfile -t files < <(find .github/workflows templates images docs README.md -type f \
  \( -name '*.yml' -o -name '*.md' -o -name Dockerfile \) | sort)
# An empty list would check nothing and pass.
[ "${#files[@]}" -gt 5 ] || { echo "check-pins: found no files to check. Run it from a Slipway checkout." >&2; exit 1; }

want_pg="$(grep -m1 -oE 'postgres:[0-9][^ ]*@sha256:[0-9a-f]{64}' images/backup/Dockerfile)"
[ -n "$want_pg" ] || err "images/backup/Dockerfile has no postgres image pinned by digest."
while IFS=: read -r file line ref; do
  [ "$ref" = "$want_pg" ] || err "$file:$line uses $ref, not $want_pg."
done < <(grep -HnoE 'postgres:[0-9][^ "'"'"'`]*' "${files[@]}")

syft() { grep -m1 -oE "SYFT_$1: \"?[0-9a-f.]+\"?" "$2" | tr -d '"' | awk '{print $2}'; }
for key in VERSION SHA256; do
  [ "$(syft "$key" .github/workflows/backup-image.yml)" = "$(syft "$key" .github/workflows/deploy.yml)" ] \
    || err ".github/workflows/backup-image.yml has a different SYFT_$key than deploy.yml."
done

tofu_default="$(awk '/tofu_version:/{f=1} f&&/default:/{gsub(/[" ]/,"",$2); print $2; exit}' .github/workflows/infra.yml)"
while IFS=: read -r file line value; do
  value="${value##*:}"; value="${value//[\" ]/}"
  [ "$value" = "$tofu_default" ] || err "$file:$line pins OpenTofu $value, not $tofu_default (infra.yml)."
done < <(grep -HnoE 'tofu_version: *"?[0-9][0-9.]*"?' .github/workflows/ci.yml)

declare -A sha_of=()
while IFS= read -r hit; do
  file="${hit%%:*}"; rest="${hit#*:}"; line="${rest%%:*}"; text="${rest#*:}"
  ref="$(sed -E 's/.*uses:[[:space:]]*([^[:space:]]+).*/\1/' <<<"$text")"
  action="${ref%@*}"
  case "$action" in ./*|\<owner\>/*|*/slipway/.github/workflows/*) continue ;; esac
  pin="${ref##*@}"
  if ! [[ "$pin" =~ ^[0-9a-f]{40}$ ]] || ! [[ "$text" =~ \#\ v[0-9] ]]; then
    err "$file:$line pins $ref without a full SHA and a version comment."
    continue
  fi
  if [ -n "${sha_of[$action]:-}" ] && [ "${sha_of[$action]}" != "$pin" ]; then
    err "$file:$line pins $action to $pin, another file pins ${sha_of[$action]}."
  fi
  sha_of[$action]="$pin"
done < <(grep -nE '^[[:space:]-]*uses:' .github/workflows/*.yml templates/*/.github/workflows/*.yml)

[ "$bad" -eq 0 ] && echo "All pins agree."
exit "$bad"
