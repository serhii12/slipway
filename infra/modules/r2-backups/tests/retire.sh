#!/usr/bin/env bash
# Checks that a plan without one app forgets its bucket, lock and lifecycle,
# deletes nothing, and passes scripts/plan-guard.sh. Needs jq and tofu, and no
# Cloudflare account. Set TOFU to test with another OpenTofu binary.
set -euo pipefail

TOFU="${TOFU:-tofu}"
cd "$(dirname "$0")/.."

"$TOFU" init -backend=false -input=false >/dev/null
# In JSON mode with -verbose, tofu test prints the plan of each plan run.
plan="$("$TOFU" test -json -verbose -filter=tests/retire.tftest.hcl \
  | jq -c 'select(.type == "test_plan" and ."@testrun" == "retire_one_app") | .test_plan')"

got="$(jq -r '.resource_changes[] | "\(.address) \(.change.actions | join(","))"' <<<"$plan" | sort)"
want="$(for app in blog:forget shop:no-op; do
  for type in cloudflare_r2_bucket cloudflare_r2_bucket_lock cloudflare_r2_bucket_lifecycle; do
    echo "module.backups[\"${app%%:*}\"].$type.this ${app#*:}"
  done
done | sort)"
if [ "$got" != "$want" ]; then
  echo "FAIL: the plan without app blog is wrong." >&2
  diff <(echo "$want") <(echo "$got") >&2 || true
  exit 1
fi
../../../scripts/plan-guard.sh <<<"$plan"
echo "ok - retiring one app forgets its bucket, lock and lifecycle, and leaves the other app alone"
