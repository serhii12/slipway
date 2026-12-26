#!/usr/bin/env bash
# Usage: tofu show -json tfplan | [UNLOCK_SERVER=<name>] [RESIZE_SERVER=<name>]
#          [REPLACE_SERVER=<name>] [DESTROY_SERVER=<name>] plan-guard.sh [--advisory]
#
# Reads the JSON of one OpenTofu plan on stdin. It lets through only the
# exact action lists below and refuses every other one:
#   any type         no-op, read, create, update
#   server           a replacement of REPLACE_SERVER with a new tailnet key,
#                    or a delete of DESTROY_SERVER
#   backup bucket,   forget, which leaves the bucket and its dumps in place
#   lock, lifecycle
#   volume           nothing more
#   other types      delete and replacement
# An update may turn the protection of a server off only when UNLOCK_SERVER
# names it. It may resize a server or turn its backups off only when
# RESIZE_SERVER names it. It must not weaken a bucket lock.
# One run names one server for one step, so a typo or a stale branch cannot
# turn an unlock or a resize into a delete.
#
# Every refusal fails, unless --advisory is given. A pull request cannot name a
# server, so its plan job passes --advisory: a refusal that one later manual run
# can lift is then a warning. The flag is an argument and not a variable, because
# the job env also holds whatever the secret store exports. It works for the
# pull_request event only.
#
# The guard does not check that a server is unlocked before a delete or a
# replacement. The provider sends the delete as it is, and Hetzner refuses it
# for a locked server. A resize asks for no unlock: the provider does not look
# at the protection, and the Hetzner API docs name no such condition.
#
# The JSON holds sensitive values in plain text. The guard prints resource
# addresses, actions and attribute names only, and it hides the errors of jq,
# which can quote the input.
set -euo pipefail

UNLOCK_SERVER="${UNLOCK_SERVER:-}"
RESIZE_SERVER="${RESIZE_SERVER:-}"
REPLACE_SERVER="${REPLACE_SERVER:-}"
DESTROY_SERVER="${DESTROY_SERVER:-}"

refuse() { echo "::error::Plan refused. $*" >&2; exit 1; }

names=0
for name in "$UNLOCK_SERVER" "$RESIZE_SERVER" "$REPLACE_SERVER" "$DESTROY_SERVER"; do
  [ -z "$name" ] || names=$((names + 1))
done
[ "$names" -le 1 ] || refuse "Set only one of unlock_server, resize_server, replace_server and destroy_server."

advisory=false
if [ "$#" -gt 0 ]; then
  [ "$#" -eq 1 ] && [ "$1" = --advisory ] || refuse "The only argument of the guard is --advisory."
  [ "${GITHUB_EVENT_NAME:-}" = pull_request ] || refuse "--advisory works only for a pull request."
  [ "$names" -eq 0 ] || refuse "--advisory takes no server name."
  advisory=true
fi

# shellcheck disable=SC2016 # The dollar signs belong to jq.
rules='
  def need(ok): if ok then . else error("unreadable plan") end;
  def acts(list): .change.actions as $a | any(list; . == $a);
  def harmless: ["no-op"], ["read"], ["create"], ["update"];
  def swap: ["delete", "create"], ["create", "delete"];
  def show: "\(.address) (\(.change.actions | join(", ")))";
  def server($name): $name != "" and .address == "module.server[\"\($name)\"].hcloud_server.this";
  # The name in the address, if the workflow inputs accept it. Only such a
  # server can be named in a manual run.
  def name: first(.address | capture("^module\\.server\\[\"(?<n>[a-z0-9]([a-z0-9-]{0,40}[a-z0-9])?)\"\\]\\.hcloud_server\\.this$").n) // null;
  def key($name): "module.server[\"\($name)\"].tailscale_tailnet_key.this";

  # The two classes of refusal. A null in runs means that no input allows it.
  def never($why): {text: "\(show): \($why)", runs: null};
  def named($inputs; $why):
    name as $n
    | if $n == null then never("no input can name this server. Keep it in the code.")
      else {text: "\(show): \($why)", runs: [$inputs[] | "\(.)=\($n)"]}
      end;

  # A provider that renames a guarded attribute must stop the guard, not blind it.
  def readable($attr):
    need((.change.before | type) == "object" and (.change.after | type) == "object"
      and (.change.after_unknown | type) == "object")
    | need((.change.before | has($attr))
      and ((.change.after | has($attr)) or (.change.after_unknown | has($attr))));
  def unknown($attr): any(.change.after_unknown[$attr] | ..; . == true);

  def protection: ["delete_protection", "rebuild_protection"];
  # A list of server attributes that this update weakens.
  def weakened: .change as $c | [
      (("delete_protection", "rebuild_protection", "backups")
        | select($c.after[.] != true and $c.after[.] != $c.before[.])),
      ("server_type" | select($c.after[.] != $c.before[.]))
    ];
  def server_update:
    ("delete_protection", "rebuild_protection", "backups", "server_type") as $attr
      | readable($attr) | select(unknown($attr))
      | never("\($attr) is unknown until apply. Set it to a fixed value.");
  def server_weakened:
    weakened as $w | ($w | join(", ")) as $list
    | if $w == [] then empty
      elif $w - protection == [] then
        select(server($unlock) | not)
        | named(["unlock_server"]; "it unlocks the server (\($list)). Only unlock_server allows that.")
      elif $w - protection != $w then
        never("it unlocks the server and weakens or resizes it in one step (\($list)). Unlock it in a change of its own first.")
      else
        select(server($resize) | not)
        | named(["resize_server"]; "it weakens or resizes the server (\($list)). Only resize_server allows that.")
      end;
  def unlocks: acts(["update"]) and (weakened | . - protection != .);
  def resizes: acts(["update"]) and (weakened - protection != []);

  # The rule ID holds the number of days, so a longer lock has a new ID. Rules
  # are compared by what they cover.
  def keeps($old):
    .enabled == true
    and ((.prefix // "") as $p | ($old.prefix // "") | startswith($p))
    and (.condition == $old.condition
      or .condition.type == "Indefinite"
      or (.condition.type == "Age" and $old.condition.type == "Age"
        and (.condition.max_age_seconds | type) == "number"
        and ($old.condition.max_age_seconds | type) == "number"
        and .condition.max_age_seconds >= $old.condition.max_age_seconds));
  def lock_update:
    readable("rules")
    | (.change.before.rules // []) as $old | (.change.after.rules // []) as $new
    | if unknown("rules") then never("the lock rules are unknown until apply. Set them to fixed values.")
      elif ($new | length) < ($old | length)
        or any($old[] | select(.enabled != false); . as $o | any($new[]; keeps($o)) | not)
      then never("it weakens the lock on the backups. Keep every rule and never lower lock_days.")
      else empty
      end;

  need(length == 1) | .[0]
  | need(type == "object")
  # OpenTofu leaves resource_changes out when it is empty. It writes these
  # other keys in every plan, so they tell an empty plan from another document.
  | need((.format_version | type) == "string" and (.format_version | startswith("1."))
      and (.terraform_version | type) == "string" and (.timestamp | type) == "string"
      and (.planned_values | type) == "object" and (.configuration | type) == "object"
      and .errored == false)
  | if has("resource_changes") then .resource_changes else [] end
  | need(type == "array")
  | need(all(.[];
      (.address | type) == "string" and (.type | type) == "string"
      and (.change.actions | type) == "array" and (.change.actions | length) > 0
      and all(.change.actions[]; type == "string")))
  | . as $changes
  | [
      (select($unlock != "" and (any(.[]; .type == "hcloud_server" and server($unlock) and unlocks) | not))
        | {text: "unlock_server=\($unlock): the plan does not unlock this server. Set delete_protection = false for it in servers first, and check the name.", runs: null}),
      (select($resize != "" and (any(.[]; .type == "hcloud_server" and server($resize) and resizes) | not))
        | {text: "resize_server=\($resize): the plan neither resizes this server in place nor turns its backups off. Change its server_type in servers first, and check the name.", runs: null}),
      (.[]
        | if acts(harmless, swap, ["delete"], ["forget"], ["forget", "create"]) | not then
            never("the guard does not know this action. Teach scripts/plan-guard.sh about it first.")
          elif .type == "hcloud_server" then
            if acts(["update"]) then server_update, server_weakened
            elif acts(harmless) then empty
            elif acts(["forget"], ["forget", "create"]) then
              never("a forgotten server runs on with nobody in charge. Keep it in the code, or delete it with destroy_server.")
            elif acts(swap) then
              if server($replace) | not then
                named(["replace_server"]; "it deletes the server and its disk and builds a new one. Only replace_server allows that, after an unlock_server run.")
              elif any($changes[]; .address == key($replace) and acts(["create"], swap)) then empty
              else never("the plan makes no new \(key($replace)), so the new server would boot with a dead key.")
              end
            elif server($destroy) then empty
            else named(["destroy_server"]; "it deletes the server and its disk for good. Only destroy_server allows that, after an unlock_server run.")
            end
          elif .type == "cloudflare_r2_bucket" or .type == "cloudflare_r2_bucket_lock" or .type == "cloudflare_r2_bucket_lifecycle" then
            if .type == "cloudflare_r2_bucket_lock" and acts(["update"]) then lock_update
            elif acts(harmless, ["forget"]) then empty
            else never("backups stay. A plan may only forget them, through lifecycle { destroy = false }.")
            end
          elif .type == "hcloud_volume" then
            if acts(harmless) then empty
            else never("no input allows this for a volume. Keep it in the code.")
            end
          elif acts(harmless, swap, ["delete"]) then empty
          else never("only backup buckets may be forgotten. Delete the resource or keep it in the code.")
          end)
    ]
  # A manual run names one server for one step, so it helps only if it lifts
  # every refusal in the plan.
  | {
      never: [.[] | select(.runs == null).text],
      named: [.[] | select(.runs != null).text],
      runs: (map(.runs // []) | if . == [] then [] else . as $all | .[0] | map(select(. as $run | all($all[]; index([$run]) != null))) end | join(" or "))
    }
'

result="$(jq -cs --arg unlock "$UNLOCK_SERVER" --arg resize "$RESIZE_SERVER" --arg replace "$REPLACE_SERVER" --arg destroy "$DESTROY_SERVER" "$rules" 2>/dev/null)" \
  || refuse "The guard cannot read the plan JSON, so it cannot tell what the plan does."
never="$(jq -r '.never[]' <<<"$result")"
named="$(jq -r '.named[]' <<<"$result")"
runs="$(jq -r '.runs' <<<"$result")"

list() { # list PREFIX LINES
  [ -z "$2" ] || while IFS= read -r line; do echo "$1$line"; done <<<"$2"
}

if [ -z "$never$named" ]; then
  echo "The plan harms no protected resource that was not named."
  exit 0
fi

if [ "$advisory" = true ] && [ -z "$never" ] && [ -n "$runs" ]; then
  list "  " "$named"
  echo "::warning::This plan needs a manual run after the merge, with mode apply and $runs. Until that run, every apply after a merge fails."
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo "### This plan needs a manual run after the merge"
      echo
      list "- " "$named"
      echo
      echo "The apply after the merge fails on purpose. Then run this workflow by hand on the default branch, with \`mode\` set to \`apply\` and \`$runs\`."
      echo "Until that run, every other infra change that is merged waits too."
    } >>"$GITHUB_STEP_SUMMARY"
  fi
  exit 0
fi

list "  cannot pass: " "$never" >&2
list "  needs a named run: " "$named" >&2
if [ -n "$never" ]; then
  refuse "No manual run lifts the lines marked cannot pass. Fix those first."
elif [ "$names" -gt 0 ]; then
  refuse "This run names one server for one step, and the plan needs more than that. Split the change."
elif [ -z "$runs" ]; then
  refuse "No single manual run allows all of this. Split the change: one server and one step at a time."
fi
refuse "Run this workflow by hand on the default branch, with mode apply and $runs."
