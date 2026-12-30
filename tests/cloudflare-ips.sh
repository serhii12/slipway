#!/usr/bin/env bash
# Runs the Cloudflare IP check of .github/workflows/infra.yml, taken from the
# file itself, and scripts/refresh-cloudflare-ips.sh. curl is a stand-in, so
# this opens no connection. Needs jq and yq 4.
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
# BAD names the list that goes wrong. EXIT is the exit status of its download,
# and BODY replaces its text.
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

for list in ips-v4 ips-v6; do
  if BAD="$list" BODY=203.0.113.0/24 step; then fail "accepted a changed $list"; fi
  says 'Cloudflare IP ranges changed'
  # The text is whole here, so only the exit status can tell.
  if BAD="$list" EXIT=18 step; then fail "accepted $list from a download that sent data and failed"; fi
  says "::error::The download of Cloudflare's list $list failed or was empty."
  for body in '' $' \n\n'; do
    if BAD="$list" BODY="$body" step; then fail "accepted an empty $list"; fi
    says "::error::The download of Cloudflare's list $list failed or was empty."
  done
done
pass "the infra step refuses a changed list, a failed download that sent data and an empty one"

cp "$WORK/$FILE" "$WORK/before"
for list in ips-v4 ips-v6; do
  for flag in --check ''; do
    if BAD="$list" EXIT=18 refresh ${flag:+"$flag"}; then fail "the refresh took $list from a download that sent data and failed"; fi
    if BAD="$list" BODY='' refresh ${flag:+"$flag"}; then fail "the refresh took an empty $list"; fi
  done
done
cmp -s "$WORK/before" "$WORK/$FILE" || fail "a failed refresh changed the file"
pass "the refresh script refuses the same downloads and leaves the file alone"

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
