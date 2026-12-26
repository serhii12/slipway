#!/usr/bin/env bash
# Tests scripts/plan-guard.sh against small plan documents. Needs only jq.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GUARD="$ROOT/scripts/plan-guard.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

SECRET=do-not-print-me
fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok - $*"; }

# change ADDRESS TYPE ACTIONS: one entry, with a value that must never be printed.
change() {
  jq -cn --arg a "$1" --arg t "$2" --argjson x "$3" --arg s "$SECRET" \
    '{address: $a, type: $t, change: {actions: $x, before: {user_data: $s}, after: {user_data: $s}}}'
}
server() { change "module.server[\"$1\"].hcloud_server.this" hcloud_server "$2"; }
key() { change "module.server[\"$1\"].tailscale_tailnet_key.this" tailscale_tailnet_key "$2"; }
# update ADDRESS TYPE BEFORE AFTER [AFTER_UNKNOWN]: one in-place update.
update() {
  jq -cn --arg a "$1" --arg t "$2" --argjson b "$3" --argjson n "$4" --argjson u "${5:-"{}"}" --arg s "$SECRET" \
    '{address: $a, type: $t, change: {actions: ["update"], before: ({user_data: $s} + $b), after: ({user_data: $s} + $n), after_unknown: $u}}'
}
# server_update NAME CHANGED [AFTER_UNKNOWN]: CHANGED goes over a locked server with backups.
SERVER='{"delete_protection":true,"rebuild_protection":true,"backups":true,"server_type":"cpx22"}'
server_update() {
  update "module.server[\"$1\"].hcloud_server.this" hcloud_server "$SERVER" "$(jq -cn "$SERVER + $2")" "${3:-"{}"}"
}
# lock_update RULES_BEFORE RULES_AFTER [AFTER_UNKNOWN]
lock_update() {
  update 'module.backups["a"].cloudflare_r2_bucket_lock.this' cloudflare_r2_bucket_lock "{\"rules\":$1}" "{\"rules\":$2}" "${3:-"{}"}"
}
# rule DAYS [PREFIX] [ENABLED]: one lock rule, with the number of days in its ID as in the module.
rule() {
  jq -cn --argjson d "$1" --arg p "${2:-}" --argjson e "${3:-true}" \
    '{id: "keep-\($d)-days", enabled: $e, prefix: (if $p == "" then null else $p end), condition: {type: "Age", date: null, max_age_seconds: ($d * 86400)}}'
}
# The keys that OpenTofu 1.13 writes in every plan (internal/command/jsonplan/plan.go).
EMPTY='{"format_version":"1.2","terraform_version":"1.13.11","planned_values":{"root_module":{}},"configuration":{"root_module":{}},"timestamp":"2026-12-26T00:00:00Z","errored":false}'
# plan ENTRY...: a whole plan document.
plan() { printf '%s\n' "$@" | jq -cs --argjson p "$EMPTY" '$p + {resource_changes: .}'; }

# EVENT and ARGS set the mode. The CI job that runs these tests has its own
# event and job summary, so both are always set here.
guard() {
  : >"$WORK/summary"
  # shellcheck disable=SC2086 # ARGS is a list of flags.
  env UNLOCK_SERVER="${UNLOCK:-}" RESIZE_SERVER="${RESIZE:-}" REPLACE_SERVER="${REPLACE:-}" DESTROY_SERVER="${DESTROY:-}" \
    GITHUB_EVENT_NAME="${EVENT:-push}" GITHUB_STEP_SUMMARY="$WORK/summary" bash "$GUARD" ${ARGS:-} >"$WORK/out" 2>&1
}
no_leak() { if grep -q "$SECRET" "$WORK/out" "$WORK/summary"; then fail "$NAME: printed a value. $(cat "$WORK/out")"; fi; }
# refused REASON: reads the plan on stdin. REASON must be in the output.
refused() {
  if guard; then fail "$NAME: allowed. $(cat "$WORK/out")"; fi
  no_leak
  grep -qF -- "$1" "$WORK/out" || fail "$NAME: wrong reason. $(cat "$WORK/out")"
  [ ! -s "$WORK/summary" ] || fail "$NAME: a refusal wrote a note"
  pass "refuses $NAME"
}
allowed() {
  guard || fail "$NAME: refused. $(cat "$WORK/out")"
  no_leak
  if grep -q '::warning::' "$WORK/out"; then fail "$NAME: allowed only with a warning"; fi
  pass "allows $NAME"
}
# advised RUN: the pull request mode passes, and names RUN in the log and in the job summary.
advised() {
  EVENT=pull_request ARGS=--advisory guard || fail "$NAME: refused. $(cat "$WORK/out")"
  no_leak
  grep -qF -- "::warning::This plan needs a manual run after the merge, with mode apply and $1. " "$WORK/out" \
    || fail "$NAME: wrong warning. $(cat "$WORK/out")"
  grep -qF -- "\`$1\`" "$WORK/summary" || fail "$NAME: wrong note. $(cat "$WORK/summary")"
  pass "warns about $NAME"
}

SWAP='["delete","create"]' SWAP2='["create","delete"]' DEL='["delete"]' NEW='["create"]' GONE='["forget"]'

NAME="a plan with no change"
plan "$(server prod-1 '["no-op"]')" | allowed
NAME="a plan with an empty list of changes"
jq -c '.resource_changes = []' <<<"$EMPTY" | allowed
NAME="a plan where OpenTofu left out the empty list of changes"
echo "$EMPTY" | allowed
NAME="an update of a server and a new server"
plan "$(server_update prod-1 '{"labels":{"a":"b"}}')" "$(server prod-2 "$NEW")" "$(key prod-2 "$NEW")" | allowed
NAME="a delete of a resource that is not protected"
plan "$(change 'module.dns.cloudflare_dns_record.this["a"]' cloudflare_dns_record "$DEL")" | allowed

NAME="a replacement of a resource that is not protected"
plan "$(change 'module.server["prod-1"].hcloud_firewall.web' hcloud_firewall "$SWAP")" \
  "$(change 'module.server["prod-1"].hcloud_firewall.two' hcloud_firewall "$SWAP2")" | allowed

only_replace="Only replace_server allows that" only_destroy="Only destroy_server allows that" only_unlock="Only unlock_server allows that" only_resize="Only resize_server allows that"
NAME="a delete of a server that nobody named"
plan "$(server prod-1 "$DEL")" | refused "with mode apply and destroy_server=prod-1."
for actions in "$SWAP" "$SWAP2"; do
  NAME="$actions of a server that nobody named"
  plan "$(server prod-1 "$actions")" "$(key prod-1 "$NEW")" | refused "with mode apply and replace_server=prod-1."
done

unknown="does not know this action"
for type in hcloud_server cloudflare_r2_bucket cloudflare_dns_record; do
  for actions in '["some-new-action"]' '["create","forget"]' '["delete","delete"]' '["update","delete"]' '["no-op","read"]'; do
    NAME="$actions of $type"
    plan "$(change 'module.server["prod-1"].hcloud_server.this' "$type" "$actions")" | DESTROY=prod-1 refused "$unknown"
  done
done
for actions in "$GONE" '["forget","create"]'; do
  NAME="$actions of a resource that is not protected"
  plan "$(change 'module.dns.cloudflare_dns_record.this["a"]' cloudflare_dns_record "$actions")" | refused "only backup buckets may be forgotten"
  NAME="$actions of a server, named or not"
  plan "$(server prod-1 "$actions")" "$(key prod-1 "$NEW")" | refused "nobody in charge"
  plan "$(server prod-1 "$actions")" "$(key prod-1 "$NEW")" | REPLACE=prod-1 refused "nobody in charge"
  plan "$(server prod-1 "$actions")" "$(key prod-1 "$NEW")" | DESTROY=prod-1 refused "nobody in charge"
done
NAME="a server at another address, even with the allowed name in it"
plan "$(change 'module.other["prod-1"].hcloud_server.this' hcloud_server "$DEL")" | DESTROY=prod-1 refused "no input can name this server"
NAME="a server with a name that the workflow inputs refuse"
plan "$(server Prod_1 "$DEL")" | refused "no input can name this server"

NAME="a replacement of the named server with a new key"
plan "$(server prod-1 "$SWAP")" "$(key prod-1 "$SWAP")" | REPLACE=prod-1 allowed
plan "$(server prod-1 "$SWAP2")" "$(key prod-1 "$NEW")" | REPLACE=prod-1 allowed
dead="would boot with a dead key"
NAME="a replacement with no new key"
plan "$(server prod-1 "$SWAP")" | REPLACE=prod-1 refused "$dead"
plan "$(server prod-1 "$SWAP")" "$(key prod-1 '["no-op"]')" | REPLACE=prod-1 refused "$dead"
NAME="a replacement with a new key for another server only"
plan "$(server prod-1 "$SWAP")" "$(key prod-2 "$SWAP")" | REPLACE=prod-1 refused "$dead"
plan "$(server prod-1 "$SWAP")" "$(key prod-1 "$DEL")" | REPLACE=prod-1 refused "$dead"
NAME="a delete with no new server through replace_server"
plan "$(server prod-1 "$DEL")" "$(key prod-1 "$SWAP")" | REPLACE=prod-1 refused "$only_destroy"
NAME="a second server next to the named one"
plan "$(server prod-1 "$SWAP")" "$(key prod-1 "$SWAP")" "$(server prod-2 "$SWAP")" | REPLACE=prod-1 refused "$only_replace"

NAME="a delete of the server named in destroy_server"
plan "$(server prod-1 "$DEL")" "$(key prod-1 "$DEL")" | DESTROY=prod-1 allowed
NAME="a replacement through destroy_server"
plan "$(server prod-1 "$SWAP")" "$(key prod-1 "$SWAP")" | DESTROY=prod-1 refused "$only_replace"
NAME="a delete of a server that destroy_server does not name"
plan "$(server prod-2 "$DEL")" | DESTROY=prod-1 refused "$only_destroy"
one="Set only one of"
NAME="two, three or four names at once"
plan "$(server prod-1 "$DEL")" | REPLACE=prod-1 DESTROY=prod-1 refused "$one"
plan "$(server prod-1 "$DEL")" | UNLOCK=prod-1 DESTROY=prod-1 refused "$one"
plan "$(server prod-1 "$SWAP")" "$(key prod-1 "$SWAP")" | UNLOCK=prod-1 REPLACE=prod-1 refused "$one"
plan "$(server prod-1 "$DEL")" | UNLOCK=prod-1 REPLACE=prod-1 DESTROY=prod-1 refused "$one"
resized="$(plan "$(server_update prod-1 '{"server_type":"cpx32"}')")"
UNLOCK=prod-1 RESIZE=prod-1 refused "$one" <<<"$resized"
RESIZE=prod-1 REPLACE=prod-1 refused "$one" <<<"$resized"
RESIZE=prod-1 DESTROY=prod-1 refused "$one" <<<"$resized"
UNLOCK=prod-1 RESIZE=prod-1 REPLACE=prod-1 DESTROY=prod-1 refused "$one" <<<"$resized"

OPEN='{"delete_protection":false,"rebuild_protection":false}'
for changed in "$OPEN" '{"delete_protection":false}' '{"rebuild_protection":false}' '{"delete_protection":null}'; do
  NAME="an unlock ($changed) of a server that unlock_server does not name"
  plan "$(server_update prod-1 "$changed")" | refused "with mode apply and unlock_server=prod-1."
  plan "$(server_update prod-1 "$changed")" | DESTROY=prod-1 refused "$only_unlock"
  plan "$(server_update prod-1 "$changed")" | REPLACE=prod-1 refused "$only_unlock"
  NAME="an unlock ($changed) of the server in unlock_server"
  plan "$(server_update prod-1 "$changed")" | UNLOCK=prod-1 allowed
done
absent="the plan does not unlock this server"
NAME="unlock_server when the plan leaves the server alone"
plan "$(server prod-1 '["no-op"]')" | UNLOCK=prod-1 refused "$absent"
echo "$EMPTY" | UNLOCK=prod-1 refused "$absent"
plan "$(server_update prod-1 '{"labels":{"a":"b"}}')" | UNLOCK=prod-1 refused "$absent"
NAME="unlock_server when the plan locks the server"
plan "$(update 'module.server["prod-1"].hcloud_server.this' hcloud_server "$(jq -cn "$SERVER + $OPEN")" "$SERVER")" | UNLOCK=prod-1 refused "$absent"
NAME="unlock_server when the plan deletes the server"
plan "$(server prod-1 "$DEL")" "$(key prod-1 "$DEL")" | UNLOCK=prod-1 refused "$only_destroy"
plan "$(server prod-1 "$DEL")" | UNLOCK=prod-1 refused "$absent"
NAME="unlock_server when the plan replaces the server"
plan "$(server prod-1 "$SWAP")" "$(key prod-1 "$SWAP")" | UNLOCK=prod-1 refused "$only_replace"
NAME="unlock_server when the plan forgets the server"
plan "$(server prod-1 "$GONE")" | UNLOCK=prod-1 refused "nobody in charge"
NAME="unlock_server for one server when the plan unlocks another"
plan "$(server_update prod-2 "$OPEN")" | UNLOCK=prod-1 refused "$absent"
plan "$(server_update prod-2 "$OPEN")" | UNLOCK=prod-1 refused "$only_unlock"
NAME="an unlock of two servers"
plan "$(server_update prod-1 "$OPEN")" "$(server_update prod-2 "$OPEN")" | UNLOCK=prod-1 refused "Split the change"
plan "$(server_update prod-1 "$OPEN")" "$(server_update prod-2 "$OPEN")" | refused "No single manual run"
for changed in '{"server_type":"cpx32"}' '{"backups":false}'; do
  NAME="an unlock together with $changed, whatever the run names"
  both="$(plan "$(server_update prod-1 "$(jq -cn "$OPEN + $changed")")")"
  refused "in one step" <<<"$both"
  UNLOCK=prod-1 refused "in one step" <<<"$both"
  RESIZE=prod-1 refused "in one step" <<<"$both"
  REPLACE=prod-1 refused "in one step" <<<"$both"
  DESTROY=prod-1 refused "in one step" <<<"$both"
  NAME="$changed alone in a run with unlock_server"
  plan "$(server_update prod-1 "$changed")" | UNLOCK=prod-1 refused "$only_resize"
done
NAME="an unlock next to another protected change"
plan "$(server_update prod-1 "$OPEN")" "$(server prod-2 "$DEL")" | UNLOCK=prod-1 refused "$only_destroy"
plan "$(server_update prod-1 "$OPEN")" "$(change hcloud_volume.data hcloud_volume "$DEL")" | UNLOCK=prod-1 refused "for a volume"
plan "$(server_update prod-1 "$OPEN")" "$(change 'module.backups["a"].cloudflare_r2_bucket.this' cloudflare_r2_bucket "$DEL")" | UNLOCK=prod-1 refused "backups stay"
NAME="an unlock next to an ordinary change"
plan "$(server_update prod-1 "$OPEN")" "$(change 'module.dns.cloudflare_dns_record.this["a"]' cloudflare_dns_record "$DEL")" | UNLOCK=prod-1 allowed

# The provider sends the delete without a look at the lock, and Hetzner refuses
# it. The guard passes both states, so a lock on the old server is no reason to stop.
for state in "$SERVER" "$(jq -cn "$SERVER + $OPEN")"; do
  locked="$(jq -r .delete_protection <<<"$state")"
  NAME="a delete and a replacement of the named server with delete_protection $locked"
  old() { server prod-1 "$1" | jq -c --argjson b "$state" '.change.before += $b'; }
  plan "$(old "$DEL")" "$(key prod-1 "$DEL")" | DESTROY=prod-1 allowed
  plan "$(old "$SWAP")" "$(key prod-1 "$SWAP")" | REPLACE=prod-1 allowed
done

for changed in '{"backups":false}' '{"backups":null}' '{"server_type":"cpx32"}' '{"server_type":"cpx32","backups":false}'; do
  attrs="$(jq -r 'keys | join(", ")' <<<"$changed")"
  NAME="an update to $changed of a server that resize_server does not name"
  plan "$(server_update prod-1 "$changed")" | refused "($attrs)"
  plan "$(server_update prod-1 "$changed")" | refused "with mode apply and resize_server=prod-1."
  plan "$(server_update prod-1 "$changed")" | REPLACE=prod-1 refused "$only_resize"
  plan "$(server_update prod-1 "$changed")" | DESTROY=prod-1 refused "$only_resize"
  plan "$(server_update prod-1 "$changed")" | RESIZE=prod-2 refused "$only_resize"
  NAME="an update to $changed of the server in resize_server"
  plan "$(server_update prod-1 "$changed")" | RESIZE=prod-1 allowed
done
for attr in backups server_type; do
  NAME="an update that leaves $attr unknown"
  plan "$(server_update prod-1 "{}" "{\"$attr\":true}" | jq -c --arg k "$attr" 'del(.change.after[$k])')" \
    | RESIZE=prod-1 refused "$attr is unknown until apply"
  NAME="an update of a server that no longer has $attr"
  plan "$(server_update prod-1 "{}" | jq -c --arg k "$attr" 'del(.change.before[$k], .change.after[$k])')" | refused "cannot read the plan JSON"
done
still="the plan neither resizes this server in place"
NAME="resize_server when the plan leaves the server alone"
plan "$(server prod-1 '["no-op"]')" | RESIZE=prod-1 refused "$still"
echo "$EMPTY" | RESIZE=prod-1 refused "$still"
plan "$(server_update prod-1 '{"labels":{"a":"b"}}')" | RESIZE=prod-1 refused "$still"
NAME="resize_server when the plan only turns the backups on"
plan "$(update 'module.server["prod-1"].hcloud_server.this' hcloud_server "$(jq -cn "$SERVER"' + {backups: false}')" "$SERVER")" | RESIZE=prod-1 refused "$still"
NAME="resize_server when the plan unlocks the server"
plan "$(server_update prod-1 "$OPEN")" | RESIZE=prod-1 refused "$only_unlock"
plan "$(server_update prod-1 "$OPEN")" | RESIZE=prod-1 refused "$still"
NAME="resize_server when the plan deletes the server"
plan "$(server prod-1 "$DEL")" "$(key prod-1 "$DEL")" | RESIZE=prod-1 refused "$only_destroy"
plan "$(server prod-1 "$DEL")" | RESIZE=prod-1 refused "$still"
NAME="resize_server when the plan replaces the server"
plan "$(server prod-1 "$SWAP")" "$(key prod-1 "$SWAP")" | RESIZE=prod-1 refused "$only_replace"
plan "$(server prod-1 "$SWAP2")" "$(key prod-1 "$NEW")" | RESIZE=prod-1 refused "$only_replace"
NAME="resize_server when the plan forgets the server"
plan "$(server prod-1 "$GONE")" | RESIZE=prod-1 refused "nobody in charge"
NAME="resize_server for one server when the plan resizes another"
plan "$(server_update prod-2 '{"server_type":"cpx32"}')" | RESIZE=prod-1 refused "$still"
NAME="resize_server for a server at another address"
plan "$(update 'module.other["prod-1"].hcloud_server.this' hcloud_server "$SERVER" "$(jq -cn "$SERVER"' + {server_type: "cpx32"}')")" | RESIZE=prod-1 refused "no input can name this server"
NAME="a resize of two servers"
two="$(plan "$(server_update prod-1 '{"server_type":"cpx32"}')" "$(server_update prod-2 '{"server_type":"cpx32"}')")"
RESIZE=prod-1 refused "Split the change" <<<"$two"
refused "No single manual run" <<<"$two"
NAME="a resize next to another protected change"
plan "$(server_update prod-1 '{"server_type":"cpx32"}')" "$(server prod-2 "$DEL")" | RESIZE=prod-1 refused "$only_destroy"
plan "$(server_update prod-1 '{"server_type":"cpx32"}')" "$(server_update prod-2 "$OPEN")" | RESIZE=prod-1 refused "$only_unlock"
plan "$(server_update prod-1 '{"server_type":"cpx32"}')" "$(change hcloud_volume.data hcloud_volume "$DEL")" | RESIZE=prod-1 refused "for a volume"
NAME="a resize next to an ordinary change"
plan "$(server_update prod-1 '{"server_type":"cpx32"}')" "$(change 'module.dns.cloudflare_dns_record.this["a"]' cloudflare_dns_record "$DEL")" | RESIZE=prod-1 allowed
NAME="an update that locks a server and turns its backups on"
plan "$(update 'module.server["prod-1"].hcloud_server.this' hcloud_server "$(jq -cn "$SERVER"' + {delete_protection: false, rebuild_protection: false, backups: false}')" "$SERVER")" | allowed

for type in cloudflare_r2_bucket cloudflare_r2_bucket_lock cloudflare_r2_bucket_lifecycle; do
  NAME="$GONE of $type"
  plan "$(change "module.backups[\"a\"].$type.this" "$type" "$GONE")" | allowed
  for actions in "$DEL" "$SWAP" "$SWAP2" '["forget","create"]'; do
    NAME="$actions of $type"
    plan "$(change "module.backups[\"a\"].$type.this" "$type" "$actions")" | DESTROY=prod-1 refused "destroy = false"
  done
done
for actions in "$DEL" "$SWAP" "$SWAP2" "$GONE" '["forget","create"]'; do
  NAME="$actions of a volume"
  plan "$(change hcloud_volume.data hcloud_volume "$actions")" | DESTROY=prod-1 refused "for a volume"
done

weaker="weakens the lock"
NAME="an update that empties the lock rules"
plan "$(lock_update "[$(rule 35)]" '[]')" | refused "$weaker"
plan "$(lock_update "[$(rule 35)]" null)" | refused "$weaker"
NAME="an update that drops one lock rule"
plan "$(lock_update "[$(rule 35),$(rule 60 logs/)]" "[$(rule 60)]")" | refused "$weaker"
NAME="an update that shortens the lock"
plan "$(lock_update "[$(rule 60)]" "[$(rule 35)]")" | refused "$weaker"
NAME="an update that turns a lock rule off"
plan "$(lock_update "[$(rule 35)]" "[$(rule 35 "" false)]")" | refused "$weaker"
NAME="an update that limits a lock rule to a prefix"
plan "$(lock_update "[$(rule 35)]" "[$(rule 35 logs/)]")" | refused "$weaker"
NAME="an update that leaves the lock rules unknown"
plan "$(lock_update "[$(rule 35)]" "[$(rule 35)]" '{"rules":[{"condition":{"max_age_seconds":true}}]}')" | refused "unknown until apply"
plan "$(lock_update "[$(rule 35)]" null '{"rules":true}')" | refused "unknown until apply"
NAME="an update that makes the lock longer or adds a rule"
plan "$(lock_update "[$(rule 35)]" "[$(rule 60)]")" | allowed
plan "$(lock_update "[$(rule 35)]" "[$(rule 60 logs/),$(rule 35)]")" | allowed

# The pull request mode.
NAME="a pull request that unlocks a server"
plan "$(server_update prod-1 "$OPEN")" | advised unlock_server=prod-1
NAME="a pull request that removes a server"
plan "$(server prod-1 "$DEL")" "$(key prod-1 "$DEL")" | advised destroy_server=prod-1
NAME="a pull request that replaces a server"
plan "$(server prod-1 "$SWAP")" | advised replace_server=prod-1
NAME="a pull request that resizes a server"
plan "$(server_update prod-1 '{"server_type":"cpx32"}')" | advised resize_server=prod-1
NAME="a pull request that resizes a server and turns its backups off"
plan "$(server_update prod-1 '{"server_type":"cpx32","backups":false}')" | advised resize_server=prod-1
pr() { EVENT=pull_request ARGS=--advisory "$@"; }
NAME="a pull request with an ordinary change"
plan "$(server_update prod-1 '{"labels":{"a":"b"}}')" | pr allowed
NAME="a pull request with a change that no input allows"
for type in cloudflare_r2_bucket cloudflare_r2_bucket_lock cloudflare_r2_bucket_lifecycle hcloud_volume; do
  for actions in "$DEL" "$SWAP" "$SWAP2"; do
    plan "$(change "module.backups[\"a\"].$type.this" "$type" "$actions")" | pr refused "cannot pass"
  done
done
plan "$(server prod-1 '["some-new-action"]')" | pr refused "$unknown"
plan "$(server prod-1 "$GONE")" | pr refused "nobody in charge"
plan "$(change 'module.other["prod-1"].hcloud_server.this' hcloud_server "$DEL")" | pr refused "no input can name"
plan "$(lock_update "[$(rule 60)]" "[$(rule 35)]")" | pr refused "$weaker"
plan "$(server_update prod-1 "{}" '{"delete_protection":true}')" | pr refused "unknown until apply"
NAME="a pull request with an allowable change next to a forbidden one"
plan "$(server_update prod-1 "$OPEN")" "$(change hcloud_volume.data hcloud_volume "$DEL")" | pr refused "for a volume"
NAME="a pull request that no single manual run can apply"
plan "$(server_update prod-1 "$OPEN")" "$(server_update prod-2 "$OPEN")" | pr refused "No single manual run"
plan "$(server_update prod-1 "$OPEN")" "$(server prod-2 "$DEL")" | pr refused "No single manual run"
plan "$(server_update prod-1 '{"server_type":"cpx32"}')" "$(server_update prod-2 '{"server_type":"cpx32"}')" | pr refused "No single manual run"
plan "$(server_update prod-1 "$(jq -cn "$OPEN"' + {server_type: "cpx32"}')")" | pr refused "in one step"
NAME="a pull request with a document that is not a plan"
echo '{}' | pr refused "cannot read the plan JSON"
printf '' | pr refused "cannot read the plan JSON"

NAME="a wrong flag"
for args in --advise advisory --advisory=true --advisory=false "--advisory --advisory" "--advisory x" --strict; do
  plan "$(server prod-1 '["no-op"]')" | EVENT=pull_request ARGS="$args" refused "only argument"
done
NAME="an empty argument"
if plan "$(server prod-1 '["no-op"]')" | GITHUB_EVENT_NAME=pull_request bash "$GUARD" "" >"$WORK/out" 2>&1; then fail "$NAME: allowed"; fi
pass "refuses $NAME"
NAME="--advisory outside a pull request"
for event in push workflow_dispatch schedule pull_request_target; do
  plan "$(server_update prod-1 "$OPEN")" | EVENT="$event" ARGS=--advisory refused "only for a pull request"
done
NAME="--advisory with no event at all"
if plan "$(server_update prod-1 "$OPEN")" | env -u GITHUB_EVENT_NAME bash "$GUARD" --advisory >"$WORK/out" 2>&1; then fail "$NAME: allowed"; fi
pass "refuses $NAME"
NAME="--advisory with a server name"
plan "$(server_update prod-1 "$OPEN")" | EVENT=pull_request ARGS=--advisory UNLOCK=prod-1 refused "takes no server name"
EVENT=pull_request ARGS=--advisory RESIZE=prod-1 refused "takes no server name" <<<"$resized"
NAME="an unlock in a pull request without the flag"
plan "$(server_update prod-1 "$OPEN")" | EVENT=pull_request refused "$only_unlock"
NAME="an unlock with variables that look like the flag"
plan "$(server_update prod-1 "$OPEN")" | advisory=true ADVISORY=true EVENT=pull_request refused "$only_unlock"

unreadable="cannot read the plan JSON"
NAME="empty input"
printf '' | refused "$unreadable"
NAME="invalid JSON"
printf '{"format_version":"1.2","x":"%s"' "$SECRET" | refused "$unreadable"
NAME="a document that is not a plan"
echo '{"format_version":"1.2"}' | refused "$unreadable"
echo '{"resource_changes":[]}' | refused "$unreadable"
echo '[]' | refused "$unreadable"
NAME="the JSON of a state, which tofu show -json prints without a plan file"
echo '{"format_version":"1.0","terraform_version":"1.13.11","values":{"root_module":{}}}' | refused "$unreadable"
for part in format_version terraform_version planned_values configuration timestamp errored; do
  NAME="a plan without $part"
  jq -c --arg k "$part" 'del(.[$k])' <<<"$EMPTY" | refused "$unreadable"
done
NAME="a plan that stopped on an error"
jq -c '.errored = true' <<<"$EMPTY" | refused "$unreadable"
NAME="a list of changes that is null"
jq -c '.resource_changes = null' <<<"$EMPTY" | refused "$unreadable"
NAME="two documents"
{ plan "$(server prod-1 '["no-op"]')"; plan "$(server prod-1 "$DEL")"; } | refused "$unreadable"
NAME="an entry with no actions"
plan '{"address":"a","type":"hcloud_server","change":{}}' | refused "$unreadable"
plan '{"address":"a","type":"hcloud_server","change":{"actions":[]}}' | refused "$unreadable"

echo "all plan-guard tests passed"
