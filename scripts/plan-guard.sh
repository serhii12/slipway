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
# RESIZE_SERVER names it. No input allows an update that restarts a server for
# another reason, or that gives it another name than its address. A create of a
# server needs a new tailnet key in the same plan, user_data that waits for it,
# and the name in its address. No create or update may weaken the lock of a
# bucket, under any resource name, and only one resource may set the lock of a
# bucket, even when nothing changes. The same goes for its lifecycle rules.
#
# One run names one server for one step, so a typo or a stale branch cannot
# turn an unlock or a resize into a delete. The plan must hold exactly one
# change of that kind. The old server must carry the name too, because a moved
# block can put another server at the address. An import can too, so neither goes
# with a named step. A delete or a replacement needs a server that is already
# unlocked: Hetzner refuses it otherwise, and the apply stops halfway.
#
# A named run that passes says what it does, with the Hetzner ID of the server. A
# second run of a replacement can delete the server that the first one made, and
# only the ID tells the two apart.
#
# Every refusal fails, unless --advisory is given. A pull request cannot name a
# server, so its plan job passes --advisory: a refusal that one later manual run
# can lift is then a warning. The flag is an argument and not a variable, because
# the job env also holds whatever the secret store exports. It works for the
# pull_request event only.
#
# The guard sees one plan. It cannot see the rules on a bucket whose lock an
# earlier plan forgot.
#
# The JSON holds sensitive values in plain text. The guard prints resource
# addresses, actions, attribute names and server IDs only, and it hides the
# errors of jq, which can quote the input.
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
  # server can be named in a manual run. A dollar sign would also match before a
  # newline at the end, so the pattern ends in \z.
  def name: first(.address | capture("\\Amodule\\.server\\[\"(?<n>[a-z0-9]([a-z0-9-]{0,40}[a-z0-9])?)\"\\]\\.hcloud_server\\.this\\z").n) // null;
  # The key that the server module puts in the user_data of this server.
  def key: "module.server[\"\(name)\"].tailscale_tailnet_key.this";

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
  # The provider powers the server off or resets it to change one of these.
  def restarting: ["public_net", "iso", "rescue"];
  # The provider reads a null as the empty value of its type, and the state can
  # hold either, so the two do not count as a change.
  def plain($attr):
    if $attr == "public_net" then (.[$attr] // []) | map(.ipv4 //= 0 | .ipv6 //= 0) | sort
    else .[$attr] // ""
    end;
  # A list of server attributes that this update weakens.
  def weakened: .change as $c | [
      (("delete_protection", "rebuild_protection", "backups")
        | select($c.after[.] != true and $c.after[.] != $c.before[.])),
      ("server_type" | select($c.after[.] != $c.before[.]))
    ];

  # It goes to the log and the job summary, so nothing but digits may pass.
  def old_id: .change.before.id | if type == "string" and test("\\A[0-9]+\\z") then . else null end;
  def tainted: .action_reason == "replace_because_tainted";
  def runbook: "Read \"A tainted server\" in docs/host-replacement.md first.";

  # Why no input can allow a protected step on this server, or empty.
  def wrong_server:
    if name == null then never("no input can name this server. Keep it in the code.")
    elif has("previous_address") and .previous_address != null then
      never("it moves the server to a new address in the same plan. Apply the move in a change of its own first.")
    elif .change.importing != null then
      never("it imports the server in the same plan. Apply the import in a change of its own first.")
    elif (.change.before | type) != "object" then never("the plan does not show the old server.")
    elif .change.before.name != name then
      never("another server lives at this address. Its name in Hetzner differs from the name in the address.")
    elif old_id == null then never("the plan does not show the Hetzner ID of the server.")
    else empty
    end;
  def wrong_target:
    first(wrong_server,
      (select(any(protection[] as $attr | .change.before[$attr]; . != false))
        # A tainted server is replaced in every plan, so no plan can unlock it.
        | if tainted then never("the server is tainted and still locked, and unlock_server cannot help. \(runbook)")
          else never("the server is still locked. Run unlock_server=\(name) first.")
          end));

  def server_update:
    . as $r
    | (protection + ["name", "backups", "server_type"] + restarting) as $guarded
    | reduce $guarded[] as $attr (.; readable($attr))
    | [$guarded[] | . as $attr | select($r | unknown($attr))] as $unknown
    | weakened as $w | ($w | join(", ")) as $list
    # The provider marks the addresses in public_net unknown when a fixed value
    # in it changes, so for these the advice to set a fixed value would be wrong.
    | def restarts($attrs): never("the provider powers the server off or resets it to change \($attrs | join(", ")). No input allows that.");
      if $unknown != [] then
        (($unknown - restarting)[] as $attr | never("\($attr) is unknown until apply. Set it to a fixed value.")),
        (($unknown - ($unknown - restarting)) as $attrs | select($attrs != []) | restarts($attrs))
      else
        ([restarting[] | . as $attr | select(($r.change.after | plain($attr)) != ($r.change.before | plain($attr)))] as $attrs
          | select($attrs != [])
          | restarts($attrs)),
        # hcloud renames a server in place. A named run finds a server by its
        # name, so the name must stay the one in the address.
        (select(.change.after.name != (name // .change.before.name))
          | never(if name == null then "it renames the server in place. No input allows that." else "the server would no longer have the name in its address. Keep both the same." end)),
        if $w == [] then empty
        elif $w - protection == [] then
          first(wrong_server, (select(server($unlock) | not)
            | named(["unlock_server"]; "it unlocks the server (\($list)). Only unlock_server allows that.")))
        elif $w - protection != $w then
          never("it unlocks the server and weakens or resizes it in one step (\($list)). Unlock it in a change of its own first.")
        else
          first(wrong_server, (select(server($resize) | not)
            | named(["resize_server"]; "it weakens or resizes the server (\($list)). Only resize_server allows that.")))
        end
      end;
  def unlocks: acts(["update"]) and (weakened | . - protection != .);
  def resizes: acts(["update"]) and (weakened - protection != []);

  # An auth key works once and for one hour, so a server that boots with an
  # older one never joins the tailnet. A pull request cannot ask for a new key.
  # replace_server does, also when a replacement stopped after the delete.
  def server_create($changes):
    if name == null then never("the guard cannot tell which tailnet key this server boots with. Make it with the server module.")
    elif (.change.after | type) != "object" or (.change.after_unknown | type) != "object" then
      never("the plan does not show the new server.")
    elif unknown("name") then never("name is unknown until apply. Set it to a fixed value.")
    elif .change.after.name != name then
      never("the new server would get another name in Hetzner than the name in its address.")
    else key as $key
      | if any($changes[]; .address == $key and acts(["create"], swap)) then
          # A new key has no value yet, so user_data that is known holds none.
          select(.change.after_unknown.user_data != true)
          | never("its user_data does not wait for the new \($key), so the new server could boot without it.")
        elif server($replace) then never("the plan makes no new \($key), so the new server would boot with a dead key.")
        else named(["replace_server"]; "the plan makes no new \($key), so the new server would boot with a dead key. replace_server makes one.")
        end
    end;

  # A parameter named $name would hide the function name, so this one is $wanted.
  def one($input; $wanted; matches):
    select($wanted != "")
    | [.[] | select(.type == "hcloud_server")] as $servers
    | ([$servers[] | select(server($wanted) and matches)] | length) as $n
    | select($n != 1)
    | ([$servers[] | name | select(. != null)] | unique | if . == [] then "none" else join(", ") end) as $held
    | {text: "\($input)=\($wanted): the plan holds \($n) matching changes for this name, and the run needs exactly one. Servers in the plan: \($held). Check the name, and that the change in servers is merged.", runs: null};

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
  def keeps_all($old):
    . as $new
    | ($new | length) >= ($old | length)
      and all($old[] | select(.enabled != false); . as $o | any($new[]; keeps($o)));

  # The provider sends a create and an update of a lock as the same request, so
  # a create replaces whatever rules the bucket has. The same goes for
  # lifecycle rules. So rules are compared per bucket, not per address. The
  # provider ignores the case of the jurisdiction and fills in default.
  def target: ["account_id", "jurisdiction", "bucket_name"];
  def bucket:
    . as $side
    | need(type == "object" and all(target[]; . as $attr | $side | has($attr)))
    | [.account_id, (.jurisdiction // "default"), .bucket_name]
    | need(all(.[]; type == "string")) | map(ascii_downcase);
  def rules_of($side): $side | need(has("rules")) | .rules // [];
  def without_ids: map(del(.id)) | sort;
  # As with $name, a parameter named $bucket would hide the function.
  def holds($kind; $wanted):
    .type == $kind and acts(["no-op"], ["create"], ["update"])
    and (. as $r | any(target[]; . as $attr | $r | unknown($attr)) | not)
    and (.change.after | bucket) == $wanted;
  # The last write wins, and OpenTofu picks the order. Two resources that the
  # plan leaves alone are refused too: the next change of one undoes the other.
  def one_writer($changes):
    . as $r
    | (.change.after | bucket) as $bucket
    | [$changes[] | select(holds($r.type; $bucket)) | .address]
    | select(length > 1)
    | . as $all | $r
    | never("\($all | length) resources set the rules of this bucket (\($all | join(", "))), and the last write wins. Keep one.");
  def bucket_rules($changes):
    . as $r
    | need((.change.after | type) == "object" and (.change.after_unknown | type) == "object")
    | [(target + ["rules"])[] | . as $attr | select($r | unknown($attr))] as $unknown
    | if $unknown != [] then
        $unknown[] as $attr | never("\($attr) is unknown until apply. Set it to a fixed value.")
      else
        (.change.after | bucket) as $bucket | rules_of(.change.after) as $new
        | if acts(["update"]) and (.change.before | bucket) != $bucket then
            never("it points at another bucket. Give each bucket a resource of its own.")
          else
            one_writer($changes),
            ([$changes[] | select(.type == $r.type and .change.before != null) | select((.change.before | bucket) == $bucket)] as $same
            | if .type == "cloudflare_r2_bucket_lock" then
                select(any($same[]; rules_of(.change.before) as $old | $new | keeps_all($old) | not))
                | never("it weakens the lock on the backups. Keep every rule and never lower lock_days.")
              else
                select(any($same[] | select(. != $r); (rules_of(.change.before) | without_ids) != ($new | without_ids)))
                | never("it changes the lifecycle rules of a bucket that another resource name holds. Keep the rules, or use a moved block.")
              end)
          end
      end;

  # What the named run does. Only read when nothing is refused, so there is
  # exactly one such change.
  def explain:
    weakened as $w
    | if server($replace) and acts(swap) then
        "replace_server=\(name) deletes server ID \(old_id) and its disk, and creates a new server."
      elif server($replace) and acts(["create"]) then
        "replace_server=\(name) creates the server. No server is deleted."
      elif server($destroy) and acts(["delete"]) then
        "destroy_server=\(name) deletes server ID \(old_id) and its disk for good."
      elif server($unlock) and unlocks then
        "unlock_server=\(name) turns off \($w | join(", ")) of server ID \(old_id). No server is deleted."
      elif server($resize) and resizes then
        ([(select($w | index(["server_type"])) | "changes server_type of server ID \(old_id). Hetzner powers it off for that."),
          (select($w | index(["backups"])) | "turns the backups of server ID \(old_id) off, which deletes the existing ones.")]
          | join(" It ")) as $steps
        | "resize_server=\(name) \($steps) No server is deleted."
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
      one("unlock_server"; $unlock; unlocks),
      one("resize_server"; $resize; resizes),
      # An interrupted replacement leaves a server that the plan only creates.
      one("replace_server"; $replace; acts(["create"], swap)),
      one("destroy_server"; $destroy; acts(["delete"])),
      (.[]
        | if acts(harmless, swap, ["delete"], ["forget"], ["forget", "create"]) | not then
            never("the guard does not know this action. Teach scripts/plan-guard.sh about it first.")
          elif .deposed != null and (.type | IN("hcloud_server", "hcloud_volume", "cloudflare_r2_bucket", "cloudflare_r2_bucket_lock", "cloudflare_r2_bucket_lifecycle"))
            and (acts(["no-op"], ["read"]) | not) then
            never("it is left over from an interrupted replacement, and no input can name it. Check it by hand at the provider. Once it is gone there, the next plan drops it.")
          elif .type == "hcloud_server" then
            if acts(["update"]) then server_update
            elif acts(["create"]) then server_create($changes)
            elif acts(harmless) then empty
            elif acts(["forget"], ["forget", "create"]) then
              never("a forgotten server runs on with nobody in charge. Keep it in the code, or delete it with destroy_server.")
            elif acts(swap) then
              # What no named run can lift comes first, or a pull request would
              # get the advice to merge a change that can never apply.
              first(wrong_target,
                (server_create($changes) | select(.runs == null)),
                (select(server($replace) | not)
                  | named(["replace_server"]; "it deletes the server and its disk and builds a new one. Only replace_server allows that.\(if tainted then " The server is tainted. \(runbook)" else "" end)")))
            else
              first(wrong_target,
                (select(server($destroy) | not)
                  | named(["destroy_server"]; "it deletes the server and its disk for good. Only destroy_server allows that.")))
            end
          elif .type == "cloudflare_r2_bucket" or .type == "cloudflare_r2_bucket_lock" or .type == "cloudflare_r2_bucket_lifecycle" then
            if .type != "cloudflare_r2_bucket" and acts(["create"], ["update"]) then bucket_rules($changes)
            elif .type != "cloudflare_r2_bucket" and acts(["no-op"]) then one_writer($changes)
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
      does: [$changes[] | select(.type == "hcloud_server") | explain],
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
does="$(jq -r '.does[]' <<<"$result")"

list() { # list PREFIX LINES
  [ -z "$2" ] || while IFS= read -r line; do echo "$1$line"; done <<<"$2"
}

if [ -z "$never$named" ]; then
  echo "The plan harms no protected resource that was not named."
  if [ "$names" -gt 0 ]; then
    [ -n "$does" ] || refuse "The guard cannot say what this named run does."
    echo "$does"
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
      {
        echo "### What this named run does"
        echo
        echo "$does"
        echo
        echo "It also applies every other change in the plan. Read the plan in the log. If a server ID here is not the one you mean, stop."
      } >>"$GITHUB_STEP_SUMMARY"
    fi
  fi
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
