#!/usr/bin/env bash
# The firewall lets only the Cloudflare ranges in, so a bad list closes the site.
# The check runs as infra.yml has it, because a copy here could drift from it.
# curl is a stand-in, because the live list changes. Needs jq and yq 4.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/refresh-cloudflare-ips.sh"
WORKFLOW="$ROOT/.github/workflows/infra.yml"
STEP="Check the Cloudflare IP list"
FILE=cloudflare-ips.auto.tfvars.json
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; [ ! -f "$WORK/out" ] || cat "$WORK/out" >&2; exit 1; }
pass() { echo "ok - $*"; }

mkdir "$WORK/bin"
# Only the list in BAD goes wrong. A step that checks one list and forgets the
# other would pass if both went wrong together.
cat >"$WORK/bin/curl" <<'SHIM'
#!/usr/bin/env bash
case "$*" in
  *https://www.cloudflare.com/ips-v4/*) list=ips-v4 text=$'192.0.2.0/24\n198.51.100.0/24' ;;
  *https://www.cloudflare.com/ips-v6/*) list=ips-v6 text=$'2001:db8::/32\n' ;;
  *) echo "unexpected: curl $*" >&2; exit 1 ;;
esac
[ "$list" = "${BAD:-}" ] || { printf '%s\n' "$text"; exit 0; }
printf '%s\n' "${BODY-$text}"
exit "${EXIT:-0}"
SHIM
chmod +x "$WORK/bin/curl"

step() {
  NAME_OF_STEP="$STEP" yq -e '.jobs[].steps[] | select(.name == strenv(NAME_OF_STEP)) | .run' "$WORKFLOW" >"$WORK/step.sh"
  (cd "$WORK" && PATH="$WORK/bin:$PATH" bash --noprofile --norc -eo pipefail step.sh) >"$WORK/out" 2>&1
}
refresh() { PATH="$WORK/bin:$PATH" bash "$SCRIPT" "$@" "$WORK/$FILE" >"$WORK/out" 2>&1; }
says() { grep -qF -- "$1" "$WORK/out" || fail "no '$1' in the log"; }

refresh || fail "the refresh"
[ "$(jq -c . "$WORK/$FILE")" = '{"cloudflare_ips":{"ipv4":["192.0.2.0/24","198.51.100.0/24"],"ipv6":["2001:db8::/32"]}}' ] || fail "the refresh wrote $(cat "$WORK/$FILE")"
step || fail "refused a current list"
refresh --check || fail "the refresh refused a current list"
pass "a current list passes"

html=$'<!DOCTYPE html>\n<title>Just a moment</title>'
other_range() { if [ "$1" = ips-v4 ]; then echo 203.0.113.0/24; else echo 2001:db8:1::/48; fi; }
# Each holds a line that is no range of the family of the list.
bad_bodies() { # bad_bodies LIST
  bad=("$html" "$(other_range "$1")"$'\n'"$html" "$(other_range "$1") x" "$(other_range "$1" | cut -d/ -f1)")
  if [ "$1" = ips-v4 ]; then
    bad+=($'192.0.2.0/24\n2001:db8::/32' 192.0.2.0/33 192.0.2.256/24 192.0.2/24)
  else
    bad+=($'2001:db8::/32\n192.0.2.0/24' 2001:db8::/129 2001:db8/32 2001:db8::g/32 2001:db8:1:2::3:4:5:6/128 1:2:3:4:5:6:7::8/64)
  fi
}

for list in ips-v4 ips-v6; do
  if BAD="$list" BODY="$(other_range "$list")" step; then fail "accepted a changed $list"; fi
  says 'Cloudflare IP ranges changed'
  bad_bodies "$list"
  for body in "${bad[@]}"; do
    if BAD="$list" BODY="$body" step; then fail "accepted $list with $body"; fi
    says "::error::Cloudflare's list $list has a line that is not an IP range of its kind."
  done
  # The text is whole here, so only the exit status can tell.
  if BAD="$list" EXIT=18 step; then fail "accepted $list from a download that sent data and failed"; fi
  says "::error::The download of Cloudflare's list $list failed or was empty."
  for body in '' $' \n\n'; do
    if BAD="$list" BODY="$body" step; then fail "accepted an empty $list"; fi
    says "::error::The download of Cloudflare's list $list failed or was empty."
  done
done
pass "the infra step refuses a changed list, a failed download that sent data, an empty one and one with another line"

cp "$WORK/$FILE" "$WORK/before"
for list in ips-v4 ips-v6; do
  for flag in --check ''; do
    if BAD="$list" EXIT=18 refresh ${flag:+"$flag"}; then fail "the refresh took $list from a download that sent data and failed"; fi
    bad_bodies "$list"
    for body in '' $' \n\t\n' "${bad[@]}"; do
      if BAD="$list" BODY="$body" refresh ${flag:+"$flag"}; then fail "the refresh took $list with '$body'"; fi
      says "Cloudflare's list $list failed to download, is empty or has a line that is not an IP range of its kind."
      cmp -s "$WORK/before" "$WORK/$FILE" || fail "a refused refresh changed the file"
    done
  done
done
pass "the refresh script refuses the same downloads and leaves the file alone"

BAD=ips-v4 BODY=$'192.0.2.0/24\n' refresh || fail "the refresh refused a shorter list"
[ "$(jq -c .cloudflare_ips.ipv4 "$WORK/$FILE")" = '["192.0.2.0/24"]' ] || fail "the refresh wrote $(cat "$WORK/$FILE")"
BAD=ips-v6 BODY=$'2001:DB8:0:0:0:0:0:0/32\n::/128\n2a06:98c0::/29' refresh || fail "the refresh refused another spelling of IPv6"
pass "a shorter list passes, because a person reads its diff"

# The drift step sends the one ping of the job, and it must see a failed check.
job="$(NAME_OF_STEP="$STEP" yq -o=json '[.jobs[] | select(.steps[].name == strenv(NAME_OF_STEP))][0].steps' "$WORKFLOW")"
jq -e --arg step "$STEP" '
  map(.name == $step) | index(true)' <<<"$job" >"$WORK/at"
jq -e --argjson at "$(cat "$WORK/at")" '
  (map((.uses // "") | startswith("Infisical/")) | index(true)) > $at' <<<"$job" >/dev/null || fail "the check runs after the secrets arrive"
# shellcheck disable=SC2016 # The dollar sign belongs to GitHub.
jq -e --argjson at "$(cat "$WORK/at")" '
  .[$at].id == "ips" and any(.[]; .env.IP_LIST == "${{ steps.ips.outcome }}")' <<<"$job" >/dev/null || fail "the drift step does not read the result of the check"
pass "the check runs before the secrets arrive, and the drift step reads its result"
echo "all cloudflare-ips tests passed"
