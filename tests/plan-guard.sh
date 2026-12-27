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
# server NAME ACTIONS [CHANGED]: CHANGED goes over the old server, which is unlocked.
# The user_data of a new server is unknown, because it waits for the new key.
server() {
  jq -cn --arg n "$1" --argjson x "$2" --argjson b "$SERVER" --argjson c "$OPEN" --argjson d "${3:-"{}"}" --arg s "$SECRET" \
    '($b + {name: $n, user_data: $s}) as $new
    | {address: "module.server[\"\($n)\"].hcloud_server.this", type: "hcloud_server", change: {actions: $x,
        before: (if $x == ["create"] then null else $new + $c + $d end),
        after: (if $x == ["delete"] or $x == ["forget"] then null elif any($x[]; . == "create") then $new | del(.id, .user_data) else $new end),
        after_unknown: (if any($x[]; . == "create") then {id: true, user_data: true} else {} end)}}'
}
key() { change "module.server[\"$1\"].tailscale_tailnet_key.this" tailscale_tailnet_key "$2"; }
# update ADDRESS TYPE BEFORE AFTER [AFTER_UNKNOWN]: one in-place update.
update() {
  jq -cn --arg a "$1" --arg t "$2" --argjson b "$3" --argjson n "$4" --argjson u "${5:-"{}"}" --arg s "$SECRET" \
    '{address: $a, type: $t, change: {actions: ["update"], before: ({user_data: $s} + $b), after: ({user_data: $s} + $n), after_unknown: $u}}'
}
# server_update NAME CHANGED [AFTER_UNKNOWN]: CHANGED goes over a locked server with backups.
NET='[{"ipv4":0,"ipv4_enabled":true,"ipv6":0,"ipv6_enabled":true}]'
SERVER='{"id":"99","name":"prod-1","delete_protection":true,"rebuild_protection":true,"backups":true,"server_type":"cpx22","iso":null,"rescue":null,"public_net":'"$NET"'}'
OPEN='{"delete_protection":false,"rebuild_protection":false}'
server_update() {
  update "module.server[\"$1\"].hcloud_server.this" hcloud_server "$(jq -cn "$SERVER + {name: \"$1\"}")" "$(jq -cn "$SERVER + {name: \"$1\"} + $2")" "${3:-"{}"}"
}
# moved FROM: marks the entry on stdin as moved from the module of server FROM.
moved() { jq -c --arg f "$1" '.previous_address = "module.server[\"\($f)\"].\(.type).this"'; }
# imported: marks the entry on stdin as imported in the same plan.
imported() { jq -c '.change.importing = {id: "99"}'; }
# tainted: marks the entry on stdin as a replacement of a tainted resource.
tainted() { jq -c '.action_reason = "replace_because_tainted"'; }
# deposed: marks the entry on stdin as the leftover of an interrupted replacement.
deposed() { jq -c '.deposed = "0a1b2c3d"'; }
# lock_update RULES_BEFORE RULES_AFTER [AFTER_UNKNOWN]
lock_update() {
  update 'module.backups["a"].cloudflare_r2_bucket_lock.this' cloudflare_r2_bucket_lock \
    "$(jq -cn "$BUCKET + {rules: $1}")" "$(jq -cn "$BUCKET + {rules: $2}")" "${3:-"{}"}"
}
BUCKET='{"account_id":"0a","jurisdiction":"default","bucket_name":"acme-a"}'
# rules KIND APP ACTIONS RULES [CHANGED] [AFTER_UNKNOWN]: one lock or lifecycle of the bucket of app a.
rules() {
  jq -cn --arg k "$1" --arg p "$2" --argjson x "$3" --argjson r "$4" --argjson b "$BUCKET" --argjson c "${5:-"{}"}" --argjson u "${6:-"{}"}" --arg s "$SECRET" \
    '($b + {rules: $r, x: $s} + $c) as $v
    | {address: "module.backups[\"\($p)\"].cloudflare_r2_bucket_\($k).this", type: "cloudflare_r2_bucket_\($k)", change: {actions: $x,
        before: (if $x == ["create"] then null else $v end), after: (if $x == ["forget"] then null else $v end), after_unknown: $u}}'
}
# expire DAYS: the lifecycle rules, with the number of days in an ID as in the module.
expire() {
  jq -cn --argjson d "$1" '[{id: "expire-after-\($d)-days", enabled: true, conditions: {prefix: ""},
    delete_objects_transition: {condition: {type: "Age", max_age: ($d * 86400), date: null}}}]'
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
# event and job summary, so both are always set here. The plan goes through a
# file: the guard can refuse before it reads stdin, and a broken pipe would then
# end this script.
guard() {
  cat >"$WORK/plan"
  : >"$WORK/summary"
  # shellcheck disable=SC2086 # ARGS is a list of flags.
  env UNLOCK_SERVER="${UNLOCK:-}" RESIZE_SERVER="${RESIZE:-}" REPLACE_SERVER="${REPLACE:-}" DESTROY_SERVER="${DESTROY:-}" \
    GITHUB_EVENT_NAME="${EVENT:-push}" GITHUB_STEP_SUMMARY="$WORK/summary" bash "$GUARD" ${ARGS:-} <"$WORK/plan" >"$WORK/out" 2>&1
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
# says TEXT: the last guard run explained the named step in the log and in the job summary.
says() {
  grep -qF -- "$1" "$WORK/out" || fail "$NAME: the log does not say '$1'. $(cat "$WORK/out")"
  grep -qF -- "$1" "$WORK/summary" || fail "$NAME: the summary does not say '$1'. $(cat "$WORK/summary")"
  pass "explains $NAME"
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

for changed in "$OPEN" '{"delete_protection":false}' '{"rebuild_protection":false}' '{"delete_protection":null}'; do
  NAME="an unlock ($changed) of a server that unlock_server does not name"
  plan "$(server_update prod-1 "$changed")" | refused "with mode apply and unlock_server=prod-1."
  plan "$(server_update prod-1 "$changed")" | DESTROY=prod-1 refused "$only_unlock"
  plan "$(server_update prod-1 "$changed")" | REPLACE=prod-1 refused "$only_unlock"
  NAME="an unlock ($changed) of the server in unlock_server"
  plan "$(server_update prod-1 "$changed")" | UNLOCK=prod-1 allowed
done
absent="unlock_server=prod-1: the plan holds 0 matching changes"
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

# Hetzner refuses to delete a locked server, and by then the tailnet key can be gone.
for changed in '{"delete_protection":true,"rebuild_protection":true}' '{"delete_protection":true}' '{"rebuild_protection":true}' '{"delete_protection":null}' '{"rebuild_protection":"false"}'; do
  NAME="a delete and a replacement of a server that is still locked ($changed)"
  locked="still locked. Run unlock_server=prod-1 first"
  gone="$(plan "$(server prod-1 "$DEL" "$changed")" "$(key prod-1 "$DEL")")"
  DESTROY=prod-1 refused "$locked" <<<"$gone"
  EVENT=pull_request ARGS=--advisory refused "$locked" <<<"$gone"
  swapped="$(plan "$(server prod-1 "$SWAP" "$changed")" "$(key prod-1 "$SWAP")")"
  REPLACE=prod-1 refused "$locked" <<<"$swapped"
  EVENT=pull_request ARGS=--advisory refused "$locked" <<<"$swapped"
done
NAME="a delete of a server whose lock the plan does not show"
plan "$(server prod-1 "$DEL" | jq -c 'del(.change.before.delete_protection)')" | DESTROY=prod-1 refused "still locked"

left="left over from an interrupted replacement"
NAME="a leftover server next to the named one"
plan "$(server prod-1 "$DEL")" "$(server prod-1 "$DEL" | deposed)" | DESTROY=prod-1 refused "$left"
plan "$(server prod-1 "$SWAP")" "$(server prod-1 "$DEL" | deposed)" "$(key prod-1 "$SWAP")" | REPLACE=prod-1 refused "$left"
NAME="a leftover server alone"
plan "$(server prod-1 "$DEL" | deposed)" | DESTROY=prod-1 refused "$left"
plan "$(server prod-1 "$DEL" | deposed)" | EVENT=pull_request ARGS=--advisory refused "$left"
NAME="a leftover of another protected type"
plan "$(change hcloud_volume.data hcloud_volume "$DEL" | deposed)" | refused "$left"
plan "$(rules lock a "$GONE" "[$(rule 35)]" | deposed)" | refused "$left"
NAME="a leftover of a resource that is not protected"
plan "$(change 'module.server["prod-1"].hcloud_firewall.web' hcloud_firewall "$DEL" | deposed)" | allowed
NAME="two deletes at the address of the named server"
plan "$(server prod-1 "$DEL")" "$(server prod-1 "$DEL")" | DESTROY=prod-1 refused "the plan holds 2 matching changes"

shifted="moves the server to a new address in the same plan"
other="another server lives at this address"
NAME="a protected step on a server that a moved block renames"
plan "$(server b "$DEL" '{"name":"a"}' | moved a)" | DESTROY=b refused "$shifted"
plan "$(server b "$SWAP" '{"name":"a"}' | moved a)" "$(key b "$SWAP")" | REPLACE=b refused "$shifted"
plan "$(server b "$DEL" | moved a)" | DESTROY=b refused "$shifted"
plan "$(server_update b "$OPEN" | moved a)" | UNLOCK=b refused "$shifted"
plan "$(server_update b '{"server_type":"cpx32"}' | moved a)" | RESIZE=b refused "$shifted"
plan "$(server b "$DEL" | moved a)" | EVENT=pull_request ARGS=--advisory refused "$shifted"
NAME="a protected step on a server with another name than its address"
plan "$(server b "$DEL" '{"name":"a"}')" | DESTROY=b refused "$other"
plan "$(server b "$SWAP" '{"name":"a"}')" "$(key b "$SWAP")" | REPLACE=b refused "$other"
plan "$(server_update b "$OPEN" | jq -c '.change.before.name = "a"')" | UNLOCK=b refused "$other"
plan "$(server_update b '{"server_type":"cpx32"}' | jq -c '.change.before.name = "a"')" | RESIZE=b refused "$other"
plan "$(server b "$DEL" '{"name":null}')" | DESTROY=b refused "$other"
NAME="a destructive change that does not show the old server"
plan "$(server b "$DEL" | jq -c '.change.before = null')" | DESTROY=b refused "does not show the old server"
plan "$(server b "$SWAP" | jq -c '.change.before = null')" "$(key b "$SWAP")" | REPLACE=b refused "does not show the old server"
NAME="a move of a server with no protected step"
plan "$(server_update b '{}' | moved a | jq -c '.change.before.name = "a"')" "$(key b '["no-op"]' | moved a)" | allowed
plan "$(server b '["no-op"]' | moved a)" | allowed

NAME="a changed or unknown public_net"
for net in '[]' '[{"ipv4":0,"ipv4_enabled":false,"ipv6":0,"ipv6_enabled":true}]' '[{"ipv4":7,"ipv4_enabled":true,"ipv6":0,"ipv6_enabled":true}]'; do
  plan "$(server_update prod-1 "{\"public_net\":$net}")" | refused "public_net"
  plan "$(server_update prod-1 "{\"public_net\":$net}")" | RESIZE=prod-1 refused "powers the server off"
  plan "$(server_update prod-1 "{\"public_net\":$net,\"server_type\":\"cpx32\"}")" | RESIZE=prod-1 refused "powers the server off"
  plan "$(server_update prod-1 "{\"public_net\":$net}")" | EVENT=pull_request ARGS=--advisory refused "powers the server off"
done
NAME="a fixed change of public_net, which hcloud 1.72.0 plans with unknown addresses"
turned="$(server_update prod-1 '{"public_net":[{"ipv4_enabled":true,"ipv6_enabled":false}]}' '{"public_net":[{"ipv4":true,"ipv6":true}]}')"
plan "$turned" | refused "powers the server off or resets it to change public_net"
if grep -qF "Set it to a fixed value" "$WORK/out"; then fail "$NAME: gives advice that cannot help. $(cat "$WORK/out")"; fi
plan "$turned" | RESIZE=prod-1 refused "powers the server off"
plan "$turned" | EVENT=pull_request ARGS=--advisory refused "powers the server off"
NAME="an unknown public_net next to another unknown value"
plan "$(server_update prod-1 '{}' '{"public_net":[{"ipv4":true}],"backups":true}')" | refused "backups is unknown until apply"
grep -qF "to change public_net" "$WORK/out" || fail "$NAME: leaves public_net out. $(cat "$WORK/out")"
NAME="a public_net with a null in the state where the plan has a zero"
plan "$(server_update prod-1 '{}' | jq -c '.change.before.public_net[0] |= (.ipv4 = null | .ipv6 = null)')" | allowed
NAME="a change that resets the server"
for changed in '{"iso":"debian.iso"}' '{"rescue":"linux64"}'; do
  plan "$(server_update prod-1 "$changed")" | refused "powers the server off or resets it"
  plan "$(server_update prod-1 "$changed")" | RESIZE=prod-1 refused "powers the server off or resets it"
done
NAME="an update of a server that no longer has public_net"
plan "$(server_update prod-1 '{}' | jq -c 'del(.change.before.public_net, .change.after.public_net)')" | refused "cannot read the plan JSON"

NAME="a new server with no new tailnet key"
plan "$(server prod-1 "$NEW")" | refused "with mode apply and replace_server=prod-1."
plan "$(server prod-1 "$NEW")" "$(key prod-1 '["no-op"]')" | refused "with mode apply and replace_server=prod-1."
plan "$(server prod-1 "$NEW")" "$(key prod-2 "$NEW")" | refused "$dead"
plan "$(server prod-1 "$NEW")" "$(key prod-1 "$DEL")" | refused "$dead"
plan "$(server prod-1 "$NEW")" "$(key prod-1 '["no-op"]')" | advised replace_server=prod-1
NAME="a new server outside the server module"
plan "$(change hcloud_server.extra hcloud_server "$NEW")" "$(key prod-1 "$NEW")" | refused "cannot tell which tailnet key"
NAME="a new server with a new tailnet key"
plan "$(server prod-1 "$NEW")" "$(key prod-1 "$SWAP")" | allowed
NAME="the rest of a replacement that stopped after the delete"
plan "$(server prod-1 "$NEW")" "$(key prod-1 "$SWAP")" | REPLACE=prod-1 allowed

for input in unlock resize replace destroy; do
  NAME="${input}_server with a name that the plan does not hold"
  typo="$(plan "$(server prod-2 '["no-op"]')" "$(server prod-1 '["no-op"]')")"
  held="${input}_server=prod-l: the plan holds 0 matching changes for this name, and the run needs exactly one. Servers in the plan: prod-1, prod-2."
  case "$input" in
    unlock) UNLOCK=prod-l refused "$held" <<<"$typo" ;;
    resize) RESIZE=prod-l refused "$held" <<<"$typo" ;;
    replace) REPLACE=prod-l refused "$held" <<<"$typo" ;;
    destroy) DESTROY=prod-l refused "$held" <<<"$typo" ;;
  esac
done
NAME="a named run of a plan with no server"
echo "$EMPTY" | DESTROY=prod-1 refused "Servers in the plan: none."
echo "$EMPTY" | REPLACE=prod-1 refused "Servers in the plan: none."

NAME="an address with a newline at the end"
plan "$(server prod-1 "$DEL" | jq -c '.address += "\n"')" | refused "no input can name this server"

NAME="an unknown lock of a server"
plan "$(server_update prod-1 '{}' '{"delete_protection":true}' | jq -c 'del(.change.after.delete_protection)')" | refused "delete_protection is unknown until apply"
if grep -qF "$only_unlock" "$WORK/out"; then fail "$NAME: two refusals for one attribute. $(cat "$WORK/out")"; fi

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
still="resize_server=prod-1: the plan holds 0 matching changes"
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
plan "$(lock_update "[$(rule 35)]" "[$(rule 35)]" '{"rules":[{"condition":{"max_age_seconds":true}}]}')" | refused "rules is unknown until apply"
plan "$(lock_update "[$(rule 35)]" null '{"rules":true}')" | refused "unknown until apply"
NAME="an update that makes the lock longer or adds a rule"
plan "$(lock_update "[$(rule 35)]" "[$(rule 60)]")" | allowed
plan "$(lock_update "[$(rule 35)]" "[$(rule 60 logs/),$(rule 35)]")" | allowed

NAME="a lock that a new resource name makes shorter"
plan "$(rules lock old "$GONE" "[$(rule 60)]")" "$(rules lock new "$NEW" "[$(rule 35)]")" | refused "$weaker"
plan "$(rules lock old "$GONE" "[$(rule 60)]")" "$(rules lock new "$NEW" null)" | refused "$weaker"
plan "$(rules lock old "$GONE" "[$(rule 60)]")" "$(rules lock new "$NEW" "[$(rule 35)]" '{"account_id":"0A","jurisdiction":"Default"}')" | refused "$weaker"
plan "$(rules lock old "$GONE" "[$(rule 60)]" '{"jurisdiction":null}')" "$(rules lock new "$NEW" "[$(rule 35)]")" | refused "$weaker"
plan "$(rules lock old "$GONE" "[$(rule 60)]")" "$(rules lock new "$NEW" "[$(rule 35)]")" | EVENT=pull_request ARGS=--advisory refused "$weaker"
NAME="a second lock resource on a bucket that keeps its first"
plan "$(rules lock old '["no-op"]' "[$(rule 60)]")" "$(rules lock new "$NEW" "[$(rule 35)]")" | refused "$weaker"
NAME="a new lock with unknown values"
for attr in account_id jurisdiction bucket_name rules; do
  plan "$(rules lock old "$GONE" "[$(rule 60)]")" "$(rules lock new "$NEW" "[$(rule 60)]" '{}' "{\"$attr\":true}" | jq -c --arg k "$attr" 'del(.change.after[$k])')" \
    | refused "$attr is unknown until apply"
done
NAME="a rule type in another case that makes the lock shorter"
plan "$(lock_update "[$(rule 60)]" "[$(rule 35 | jq -c '.condition.type = "age"')]")" | refused "$weaker"
NAME="a lock that moves to another bucket in place"
plan "$(lock_update "[$(rule 35)]" "[$(rule 35)]" | jq -c '.change.after.jurisdiction = "eu"')" | refused "points at another bucket"
NAME="a lock that a new resource name keeps or makes longer"
plan "$(rules lock old "$GONE" "[$(rule 35)]")" "$(rules lock new "$NEW" "[$(rule 35)]")" | allowed
plan "$(rules lock old "$GONE" "[$(rule 35)]")" "$(rules lock new "$NEW" "[$(rule 60)]")" | allowed
NAME="a shorter lock on another bucket"
for changed in '{"bucket_name":"acme-b"}' '{"account_id":"0b"}' '{"jurisdiction":"eu"}'; do
  plan "$(rules lock old "$GONE" "[$(rule 60)]")" "$(rules lock new "$NEW" "[$(rule 35)]" "$changed")" | allowed
done
NAME="lifecycle rules that change under a new resource name"
plan "$(rules lifecycle old "$GONE" "$(expire 60)")" "$(rules lifecycle new "$NEW" "$(expire 42)")" | refused "changes the lifecycle rules"
plan "$(rules lifecycle old "$GONE" "$(expire 60)")" "$(rules lifecycle new "$NEW" null)" | refused "changes the lifecycle rules"
plan "$(rules lifecycle old "$GONE" "$(expire 60)")" "$(rules lifecycle new "$NEW" null '{}' '{"rules":true}')" | refused "rules is unknown until apply"
NAME="lifecycle rules that stay the same under a new resource name"
plan "$(rules lifecycle old "$GONE" "$(expire 60)")" "$(rules lifecycle new "$NEW" "$(expire 60)")" | allowed
NAME="lifecycle rules that change in place"
plan "$(rules lifecycle a '["update"]' "$(expire 60)" | jq -c --argjson r "$(expire 42)" '.change.after.rules = $r')" | allowed

import="imports the server in the same plan"
NAME="a protected step on a server that the same plan imports"
plan "$(server prod-1 "$SWAP" | imported)" "$(key prod-1 "$SWAP")" | REPLACE=prod-1 refused "$import"
plan "$(server prod-1 "$SWAP2" | imported)" "$(key prod-1 "$NEW")" | REPLACE=prod-1 refused "$import"
plan "$(server prod-1 "$DEL" | imported)" | DESTROY=prod-1 refused "$import"
plan "$(server_update prod-1 "$OPEN" | imported)" | UNLOCK=prod-1 refused "$import"
plan "$(server_update prod-1 '{"server_type":"cpx32"}' | imported)" | RESIZE=prod-1 refused "$import"
plan "$(server_update prod-1 "$OPEN" | imported)" | EVENT=pull_request ARGS=--advisory refused "$import"
NAME="an import whose ID is unknown next to a replacement"
plan "$(server prod-1 "$SWAP" | jq -c '.change.importing = {unknown: true}')" "$(key prod-1 "$SWAP")" | REPLACE=prod-1 refused "$import"
NAME="an import of a server with no protected step"
plan "$(server_update prod-1 '{"labels":{"a":"b"}}' | imported)" | allowed
NAME="an import of a backup bucket with a new lock and lifecycle rule"
plan "$(change 'module.backups["a"].cloudflare_r2_bucket.this' cloudflare_r2_bucket '["no-op"]' | imported)" \
  "$(rules lock a "$NEW" "[$(rule 35)]")" "$(rules lifecycle a "$NEW" "$(expire 42)")" | allowed

misnamed="would get another name in Hetzner than the name in its address"
NAME="a new server with another name than its address"
plan "$(server a "$NEW" | jq -c '.change.after.name = "b"')" "$(key a "$NEW")" | refused "$misnamed"
plan "$(server a "$NEW" | jq -c '.change.after.name = "b"')" "$(key a "$SWAP")" | REPLACE=a refused "$misnamed"
plan "$(server a "$NEW" | jq -c '.change.after.name = null')" "$(key a "$NEW")" | refused "$misnamed"
plan "$(server a "$NEW" | jq -c '.change.after.name = "b"')" "$(key a "$NEW")" | EVENT=pull_request ARGS=--advisory refused "$misnamed"
for actions in "$SWAP" "$SWAP2"; do
  plan "$(server a "$actions" | jq -c '.change.after.name = "b"')" "$(key a "$SWAP")" | REPLACE=a refused "$misnamed"
done
NAME="a new server whose name is unknown"
for actions in "$NEW" "$SWAP"; do
  plan "$(server a "$actions" | jq -c 'del(.change.after.name) | .change.after_unknown.name = true')" "$(key a "$SWAP")" | REPLACE=a refused "name is unknown until apply"
done
NAME="an update that gives a server another name than its address"
renamed="$(plan "$(server_update prod-1 '{"name":"prod-2"}')")"
kept="would no longer have the name in its address"
refused "$kept" <<<"$renamed"
EVENT=pull_request ARGS=--advisory refused "$kept" <<<"$renamed"
UNLOCK=prod-1 refused "$kept" <<<"$renamed"
RESIZE=prod-1 refused "$kept" <<<"$renamed"
REPLACE=prod-1 refused "$kept" <<<"$renamed"
DESTROY=prod-1 refused "$kept" <<<"$renamed"
plan "$(server_update prod-1 '{"name":null}')" | refused "$kept"
plan "$(server_update prod-1 "$(jq -cn "$OPEN"' + {name: "prod-2"}')")" | UNLOCK=prod-1 refused "$kept"
plan "$(server_update prod-1 '{"name":"prod-2","server_type":"cpx32"}')" | RESIZE=prod-1 refused "$kept"
NAME="a rename of a server outside the server module"
plan "$(update hcloud_server.extra hcloud_server "$SERVER" "$(jq -cn "$SERVER"' + {name: "prod-2"}')")" | refused "renames the server in place"
NAME="an update that leaves the name of a server unknown"
plan "$(server_update prod-1 '{}' '{"name":true}' | jq -c 'del(.change.after.name)')" | refused "name is unknown until apply"
NAME="an update that gives a server the name in its address back"
plan "$(server_update prod-1 '{}' | jq -c '.change.before.name = "prod-2"')" | allowed
NAME="an update of the labels only"
plan "$(server_update prod-1 '{"labels":{"a":"b"}}')" | allowed
plan "$(update hcloud_server.extra hcloud_server "$SERVER" "$(jq -cn "$SERVER"' + {labels: {a: "b"}}')")" | allowed
stale="does not wait for the new"
NAME="a new server whose user_data is known before the new key exists"
for actions in "$NEW" "$SWAP" "$SWAP2"; do
  plan "$(server a "$actions" | jq -c --arg s "$SECRET" '.change.after.user_data = $s | del(.change.after_unknown.user_data)')" "$(key a "$SWAP")" | REPLACE=a refused "$stale"
  plan "$(server a "$actions" | jq -c '.change.after_unknown.user_data = false')" "$(key a "$SWAP")" | REPLACE=a refused "$stale"
done
plan "$(server a "$NEW" | jq -c 'del(.change.after_unknown.user_data)')" "$(key a "$NEW")" | refused "$stale"

# The advice to name the server must not hide a refusal that the named run meets again.
NAME="a pull request for a replacement that the named run refuses for good"
for actions in "$SWAP" "$SWAP2"; do
  for newkey in '["no-op"]' "$SWAP"; do
    plan "$(server a "$actions" | jq -c '.change.after.name = "b"')" "$(key a "$newkey")" | EVENT=pull_request ARGS=--advisory refused "$misnamed"
    plan "$(server a "$actions" | jq -c 'del(.change.after.name) | .change.after_unknown.name = true')" "$(key a "$newkey")" | EVENT=pull_request ARGS=--advisory refused "name is unknown until apply"
  done
  plan "$(server a "$actions" | jq -c 'del(.change.after_unknown.user_data)')" "$(key a "$SWAP")" | EVENT=pull_request ARGS=--advisory refused "$stale"
done
NAME="a pull request for a replacement that waits for the key of the named run"
for actions in "$SWAP" "$SWAP2"; do
  plan "$(server a "$actions")" "$(key a '["no-op"]')" | advised replace_server=a
  # With the old key, user_data is known. The named run makes it unknown.
  plan "$(server a "$actions" | jq -c 'del(.change.after_unknown.user_data)')" "$(key a '["no-op"]')" | advised replace_server=a
  plan "$(server a "$actions")" "$(key a "$SWAP")" | advised replace_server=a
done

NAME="what a named run does"
plan "$(server prod-1 "$SWAP")" "$(key prod-1 "$SWAP")" | REPLACE=prod-1 allowed
says "replace_server=prod-1 deletes server ID 99 and its disk, and creates a new server."
plan "$(server prod-1 "$SWAP2")" "$(key prod-1 "$NEW")" | REPLACE=prod-1 allowed
says "replace_server=prod-1 deletes server ID 99 and its disk, and creates a new server."
plan "$(server prod-1 "$NEW")" "$(key prod-1 "$SWAP")" | REPLACE=prod-1 allowed
says "replace_server=prod-1 creates the server. No server is deleted."
plan "$(server prod-1 "$DEL")" | DESTROY=prod-1 allowed
says "destroy_server=prod-1 deletes server ID 99 and its disk for good."
plan "$(server_update prod-1 "$OPEN")" | UNLOCK=prod-1 allowed
says "unlock_server=prod-1 turns off delete_protection, rebuild_protection of server ID 99. No server is deleted."
plan "$(server_update prod-1 '{"server_type":"cpx32"}')" | RESIZE=prod-1 allowed
says "resize_server=prod-1 changes server_type of server ID 99. Hetzner powers it off for that. No server is deleted."
plan "$(server_update prod-1 '{"backups":false}')" | RESIZE=prod-1 allowed
says "resize_server=prod-1 turns the backups of server ID 99 off, which deletes the existing ones. No server is deleted."
NAME="a run with no name"
plan "$(server prod-1 "$NEW")" "$(key prod-1 "$NEW")" | allowed
[ ! -s "$WORK/summary" ] || fail "$NAME: wrote a note"
NAME="a protected step on a server whose ID the plan does not show"
for id in null '""' '"99\n::warning::x"' '"abc"'; do
  plan "$(server prod-1 "$SWAP" "{\"id\":$id}")" "$(key prod-1 "$SWAP")" | REPLACE=prod-1 refused "does not show the Hetzner ID"
done

NAME="a replacement of a tainted server that is still locked"
broken="$(plan "$(server prod-1 "$SWAP" '{"delete_protection":true,"rebuild_protection":true}' | tainted)" "$(key prod-1 "$SWAP")")"
section='"A tainted server" in docs/host-replacement.md'
refused "$section" <<<"$broken"
REPLACE=prod-1 refused "$section" <<<"$broken"
UNLOCK=prod-1 refused "$section" <<<"$broken"
EVENT=pull_request ARGS=--advisory refused "$section" <<<"$broken"
if grep -qF "Run unlock_server" "$WORK/out"; then fail "$NAME: sends the operator to an unlock that cannot work"; fi
NAME="a replacement of a tainted server that nobody named"
plan "$(server prod-1 "$SWAP" | tainted)" "$(key prod-1 '["no-op"]')" | refused "$section"

twice="set the rules of this bucket"
for kind in lock lifecycle; do
  if [ "$kind" = lock ]; then long="[$(rule 35)]" short="[$(rule 1)]"; else long="$(expire 42)" short="$(expire 1)"; fi
  NAME="two new $kind resources on one bucket"
  plan "$(rules "$kind" a "$NEW" "$long")" "$(rules "$kind" b "$NEW" "$short")" | refused "$twice"
  plan "$(rules "$kind" a "$NEW" "$long")" "$(rules "$kind" b "$NEW" "$long")" | refused "$twice"
  plan "$(rules "$kind" a "$NEW" "$long")" "$(rules "$kind" b "$NEW" "$short" '{"account_id":"0A","jurisdiction":"Default"}')" | refused "$twice"
  plan "$(rules "$kind" a "$NEW" "$long")" "$(rules "$kind" b "$NEW" "$short" '{"jurisdiction":null}')" | refused "$twice"
  plan "$(rules "$kind" a "$NEW" "$long")" "$(rules "$kind" b "$NEW" "$short")" | EVENT=pull_request ARGS=--advisory refused "$twice"
  NAME="a second $kind resource next to one that stays or changes"
  plan "$(rules "$kind" a '["no-op"]' "$long")" "$(rules "$kind" b "$NEW" "$long")" | refused "$twice"
  plan "$(rules "$kind" a '["update"]' "$long")" "$(rules "$kind" b '["update"]' "$long")" | refused "$twice"
  NAME="two $kind resources on one bucket that the plan leaves alone"
  same="$(plan "$(rules "$kind" a '["no-op"]' "$long")" "$(rules "$kind" b '["no-op"]' "$long")")"
  refused "$twice" <<<"$same"
  EVENT=pull_request ARGS=--advisory refused "$twice" <<<"$same"
  plan "$(rules "$kind" a '["no-op"]' "$long")" "$(rules "$kind" b '["no-op"]' "$long" '{"account_id":"0A","jurisdiction":null}')" | refused "$twice"
  NAME="a plan that forgets one of two $kind resources on one bucket"
  plan "$(rules "$kind" a '["no-op"]' "$long")" "$(rules "$kind" b "$GONE" "$long")" | allowed
  NAME="one $kind resource on a bucket, whatever happens to it"
  for actions in '["no-op"]' "$NEW" '["update"]' "$GONE"; do
    plan "$(rules "$kind" a "$actions" "$long")" "$(rules "$kind" b '["no-op"]' "$long" '{"bucket_name":"acme-b"}')" | allowed
  done
  NAME="one new $kind resource for each of two buckets"
  for changed in '{"bucket_name":"acme-b"}' '{"account_id":"0b"}' '{"jurisdiction":"eu"}'; do
    plan "$(rules "$kind" a "$NEW" "$long")" "$(rules "$kind" b "$NEW" "$long" "$changed")" | allowed
  done
done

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
