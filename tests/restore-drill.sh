#!/usr/bin/env bash
# Runs the steps of .github/workflows/restore-drill.yml, taken from the file
# itself, against the local Docker. Two drills start at the same moment, and
# only one scratch Postgres may run at a time. Needs Docker, yq 4, jq and openssl.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORKFLOW="$ROOT/.github/workflows/restore-drill.yml"
PG_IMAGE="$(yq -e '.on.workflow_call.inputs.scratch_image.default' "$WORKFLOW")"
CLAIM=slipway-drill-claim
WORK="$(mktemp -d)"
ID="t$$"
cleanup() {
  local app
  # shellcheck disable=SC2046 # one word per job
  kill $(jobs -p) 2>/dev/null || true
  wait 2>/dev/null || true
  docker ps -aq --filter "label=slipway.test=$ID" | xargs docker rm -fv >/dev/null 2>&1 || true
  for app in "$ID-a" "$ID-b"; do
    docker ps -aq --filter "label=slipway.drill=$app" | xargs docker rm -fv >/dev/null 2>&1 || true
    docker ps -aq --filter "label=slipway.drill.owner=acme/$app/prod" | xargs docker rm -fv >/dev/null 2>&1 || true
    docker network ls -q --filter "label=slipway.drill=$app" | xargs docker network rm >/dev/null 2>&1 || true
  done
  rm -rf "$WORK"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; [ ! -f "$WORK/out" ] || cat "$WORK/out" >&2; exit 1; }
pass() { echo "ok - $*"; }

mkdir -p "$WORK/bin" "$WORK/home"
REAL_DOCKER="$(command -v docker)"
export REAL_DOCKER MADE="$WORK/made" RUNNER_TEMP="$WORK"
# The workflow reaches the server over SSH. Here the server is this machine.
cat >"$WORK/bin/docker" <<'SHIM'
#!/usr/bin/env bash
unset DOCKER_HOST
[ -z "${FAKE_DOCKER_DOWN:-}" ] || { echo "Cannot connect to the Docker daemon" >&2; exit 1; }
# FAKE_STUCK plays a server that refuses to delete a container, and FAKE_BLIND one
# that cannot list the networks of this run.
# Docker connects over SSH, which refuses a host that known_hosts does not name.
grep -qs "^$HOST " "$HOME/.ssh/known_hosts" || { echo "Host key verification failed." >&2; exit 1; }
case "$1 $*" in
  "rm "*) [ -z "${FAKE_STUCK:-}" ] || { echo "cannot remove container" >&2; exit 1; } ;;
  "network network ls"*slipway.drill.run=*) [ -z "${FAKE_BLIND:-}" ] || { echo "cannot list networks" >&2; exit 1; } ;;
  # The containers are gone after the drill, so their limits are read here.
  "run "*)
    id="$("$REAL_DOCKER" "$@")" || exit
    "$REAL_DOCKER" inspect --format '{{.Name}} {{.HostConfig.Memory}} {{.HostConfig.NanoCpus}} {{json .Config.Entrypoint}} {{json .Config.Cmd}}' "$id" >>"$MADE"
    echo "$id"
    exit ;;
esac
exec "$REAL_DOCKER" "$@"
SHIM
# shellcheck disable=SC2016 # the shim expands this
printf '#!/bin/sh\n[ -z "$FAKE_NO_SCAN" ] || exit 1\necho "$3 ssh-ed25519 AAAA"\n' >"$WORK/bin/ssh-keyscan"
printf '#!/bin/sh\nexec /bin/sleep 0.3\n' >"$WORK/bin/sleep"
chmod +x "$WORK/bin/"*

# step OUT NAME: runs one step as Actions does. The waits are cut to seconds.
step() {
  local out="$1" file
  file="$(mktemp "$WORK/step.XXXXXX")"
  NAME_OF_STEP="$2" yq -e '.jobs.drill.steps[] | select(.name == strenv(NAME_OF_STEP)) | .run' "$WORKFLOW" \
    | sed -e "s/SECONDS + 1200/SECONDS + ${WAIT:-40}/" -e 's/-ge 120 /-ge 2 /' >"$file"
  HOME="$WORK/home" PATH="$WORK/bin:$PATH" bash --noprofile --norc -eo pipefail "$file" >"$out" 2>&1
}
says() { grep -qF -- "$1" "$WORK/out" || fail "no '$1' in the log"; }

export HOST=prod-1 SSH_USER=deploy SCRATCH_IMAGE="$PG_IMAGE" SCRATCH_MEMORY=512m SCRATCH_CPUS=1
export AGE_IDENTITY=none MAX_DUMP_AGE_HOURS=26 GITHUB_RUN_ID="$ID" GITHUB_RUN_ATTEMPT=1

INPUTS="Check the inputs"
DRILL="Restore the newest dump into a scratch database"
CLEANUP="Write the cleanup that two steps share"
CANCELLED="Remove what a cancelled drill left"

inputs() { step "$WORK/out" "$INPUTS"; }
refuses() { if inputs; then fail "accepted $1"; fi; says "$2"; }
export APP=shop
inputs || fail "refused good inputs"
for ending in app owner backup; do APP="shop-$ending" refuses "the app shop-$ending" 'app must not end in -app, -owner or -backup'; done
APP=Shop refuses "the app Shop" 'app, host or ssh_user'
HOST='prod;1' refuses "a bad host" 'app, host or ssh_user'
for good in 1m 512m 2g; do SCRATCH_MEMORY="$good" inputs || fail "refused scratch_memory $good"; done
for bad in '' 0 0m 512 512k 1.5g -1g '1g 2g'; do SCRATCH_MEMORY="$bad" refuses "scratch_memory '$bad'" 'scratch_memory must be'; done
for good in 1 0.5 1.5 0.05 16; do SCRATCH_CPUS="$good" inputs || fail "refused scratch_cpus $good"; done
for bad in '' 0 0.0 .5 -1 1. two '1 2'; do SCRATCH_CPUS="$bad" refuses "scratch_cpus '$bad'" 'scratch_cpus must be'; done
pass "Check the inputs refuses a bad cap, a bad name and a reserved ending"

# Two apps with a backup container each. This drill.sh waits for the scratch
# Postgres, then stays for a moment, so that a second one would overlap.
docker pull -q "$PG_IMAGE" >/dev/null
# shellcheck disable=SC2016 # the container expands these
printf '#!/bin/bash\nuntil pg_isready -q -h "$SCRATCH"; do sleep 0.1; done\n[ ! -e /tmp/broken ] || exit 7\nsleep 2\necho "Drill passed for $APP"\n' >"$WORK/drill.sh"
for app in "$ID-a" "$ID-b"; do
  docker create --name "$app-backup" --label "slipway.test=$ID" -e APP="$app" --entrypoint sleep "$PG_IMAGE" infinity >/dev/null
  docker cp -q "$WORK/drill.sh" "$app-backup:/drill.sh"
  docker start "$app-backup" >/dev/null
  docker exec -u root "$app-backup" chmod 0755 /drill.sh
done

cancelled() { APP="$ID-a" OWNER="acme/$ID-a/prod" step "$WORK/out" "$CANCELLED"; }
# A cancel can come between any two steps, or in the middle of the first one.
if FAKE_NO_SCAN=1 step "$WORK/out" "$CLEANUP"; then fail "went on without the host key"; fi
cancelled || fail "the cancel step needs a host key before anything was made"
step "$WORK/out" "$CLEANUP" || fail "the cleanup step"
cancelled || fail "the cancel step needs a drill that got its host key"
pass "a cancel before the drill has nothing to remove and does not fail"

# drill APP ENVIRONMENT RUN: one job. Its log is $WORK/log-APP-ENVIRONMENT.
drill() {
  APP="$ID-$1" OWNER="acme/$ID-$1/$2" GITHUB_RUN_ID="$3" step "$WORK/log-$1-$2" "$DRILL"
}
# A live stream, because Docker keeps only the last 256 events of the machine.
docker events --filter type=container --filter event=start --filter event=die \
  --format '{{.Action}} {{.Actor.Attributes.name}}' >"$WORK/events" &
# most LINE: the largest number of scratch containers that ran at one time, and
# how many ran at all, in the events after LINE.
most() {
  tail -n "+$(($1 + 1))" "$WORK/events" | awk -v id="drill-$ID" \
    'index($2, id) == 1 { if ($1 == "start") { n++; total++ } else n--; if (n > max) max = n } END { print max + 0, total + 0 }'
}
clean() { # clean WHEN: nothing of these drills is left
  local left
  left="$(docker ps -a --format '{{.Names}}' | grep -E "^(drill-$ID|$CLAIM\$)" || true)
$(docker network ls --format '{{.Name}}' | grep "^drill-$ID" || true)"
  [ -z "${left//$'\n'/}" ] || fail "left over after $1: $left"
}
together() { # together RUN APP ENVIRONMENT APP ENVIRONMENT
  local from rc=0 first seen
  from="$(wc -l <"$WORK/events")"
  drill "$2" "$3" "$1-1" & first=$!
  drill "$4" "$5" "$1-2" || rc=$?
  wait "$first" || rc=$?
  cat "$WORK/log-$2-$3" "$WORK/log-$4-$5" >"$WORK/out"
  [ "$rc" -eq 0 ] || fail "one of two drills at the same moment failed"
  sleep 1
  seen="$(most "$from")"
  [ "$seen" = "1 2" ] || fail "at most and in total, these scratch containers ran: $seen"
  says 'Waiting for another drill'
  clean "$1"
}
together two-apps a prod b prod
pass "two apps at the same moment: both drills pass, one scratch Postgres at a time"
together two-environments a prod a staging
pass "two environments of one app at the same moment: neither removes the other"

docker exec "$ID-a-backup" touch /tmp/broken
rc=0; drill a prod broken || rc=$?
[ "$rc" -eq 7 ] || fail "a drill that failed with 7 gave $rc"
clean "a failed drill"
rc=0; (export FAKE_STUCK=1; drill a prod broken-and-stuck) || rc=$?
[ "$rc" -eq 7 ] || fail "a failed cleanup changed the exit status of a failed drill to $rc"
docker ps -aq --filter "label=slipway.drill.owner=acme/$ID-a/prod" | xargs docker rm -fv >/dev/null
docker exec -u root "$ID-a-backup" rm /tmp/broken
if (export FAKE_DOCKER_DOWN=1; drill a prod down); then fail "a drill passed without a server"; fi
pass "a failed drill releases the claim and leaves nothing"

for fault in FAKE_STUCK FAKE_BLIND; do
  if (export "$fault=1"; drill a prod "$fault"); then fail "a drill passed although its cleanup failed with $fault"; fi
  cp "$WORK/log-a-prod" "$WORK/out"
  says "Drill passed for $ID-a"
  says 'Cannot remove everything with the label'
  # The next drill of the same owner takes the rest away.
  drill a prod "after-$fault" || { cp "$WORK/log-a-prod" "$WORK/out"; fail "a drill after $fault"; }
  clean "$fault"
done
pass "a drill that passed turns red when its cleanup fails"

# The claim must outlive the job, and the scratch Postgres must end before the claim.
: >"$WORK/made"
SCRATCH_MEMORY=300m SCRATCH_CPUS=0.5 drill a prod limits || fail "a drill with other caps"
grep -qxF "/$CLAIM 16777216 0 [\"sleep\"] [\"3600\"]" "$WORK/made" || fail "the claim ran as $(cat "$WORK/made")"
grep -qxF "/drill-$ID-a-limits-1 314572800 500000000 [\"timeout\"] [\"-s\",\"INT\",\"-k\",\"60\",\"2700\",\"docker-entrypoint.sh\",\"postgres\"]" "$WORK/made" \
  || fail "the scratch Postgres ran as $(cat "$WORK/made")"
[ "$(yq -e '.jobs.drill.timeout-minutes' "$WORKFLOW")" -lt 60 ] || fail "a job can outlive its claim of an hour"
pass "the claim and the scratch Postgres have their lifetime, and the scratch Postgres has its caps"

# hold STATE OWNER: another run holds the claim.
hold() {
  local how=(run -d)
  [ "$1" = running ] || how=(create)
  docker "${how[@]}" --rm --name "$CLAIM" --label "slipway.test=$ID" --label slipway.drill=_claim \
    --label "slipway.drill.owner=$2" --label slipway.drill.run=dead --entrypoint sleep "$PG_IMAGE" 60 >/dev/null
}
hold running "acme/$ID-b/prod"
if WAIT=2 drill a prod blocked; then fail "took a claim that another app holds"; fi
cp "$WORK/log-a-prod" "$WORK/out"
says 'Another drill still runs on prod-1 after 20 minutes: dead'
[ "$(docker inspect -f '{{.State.Running}}' "$CLAIM")" = true ] || fail "removed the claim of another app"
docker rm -f "$CLAIM" >/dev/null
pass "a drill gives up at the deadline and leaves the claim of another app alone"

hold created "acme/$ID-b/prod"
drill a prod never-started || { cp "$WORK/log-a-prod" "$WORK/out"; fail "a claim that never started blocks for ever"; }
grep -q 'which never started' "$WORK/log-a-prod" || fail "took a claim without a word"
clean "a claim that never started"
hold running "acme/$ID-a/prod"
docker network create --internal --label "slipway.drill=$ID-a" --label "slipway.drill.owner=acme/$ID-a/prod" "drill-$ID-dead" >/dev/null
docker network connect "drill-$ID-dead" "$ID-a-backup"
drill a prod after-dead || { cp "$WORK/log-a-prod" "$WORK/out"; fail "a dead run of the same app and environment blocks the next"; }
clean "a dead run"
[ "$(docker run --rm --entrypoint sh "$PG_IMAGE" -c 'timeout 1 sleep 9; echo $?')" = 124 ] || fail "timeout does not end sleep"
pass "a stale claim is recovered, and so is what a dead run of the same owner left"

# The runner killed the step, so no trap ran. Another app holds objects too.
left() { docker ps -aq --filter "label=slipway.drill.owner=$1"; docker network ls -q --filter "label=slipway.drill.owner=$1"; }
hold running "acme/$ID-a/prod"
for app in "$ID-a" "$ID-b"; do
  docker network create --internal --label "slipway.drill=$app" --label "slipway.drill.owner=acme/$app/prod" "drill-$app-cancelled" >/dev/null
  docker network connect "drill-$app-cancelled" "$app-backup"
done
[ "$(NAME_OF_STEP="$CANCELLED" yq -e '.jobs.drill.steps[] | select(.name == strenv(NAME_OF_STEP)) | .if' "$WORKFLOW")" = 'cancelled()' ] || fail "the cancel step runs at another time"
if (export FAKE_STUCK=1; cancelled); then fail "the cancel step hides a failed cleanup"; fi
cancelled || fail "the cancel step"
[ -z "$(left "acme/$ID-a/prod")" ] || fail "the cancel step left: $(left "acme/$ID-a/prod")"
[ -n "$(left "acme/$ID-b/prod")" ] || fail "the cancel step removed the network of another app"
[[ "$(docker inspect --format '{{json .NetworkSettings.Networks}}' "$ID-a-backup")" != *cancelled* ]] || fail "the backup container is still on the network"
docker network disconnect -f "drill-$ID-b-cancelled" "$ID-b-backup"
docker network rm "drill-$ID-b-cancelled" >/dev/null
# Cancelled before the cleanup was written: nothing exists yet.
RUNNER_TEMP="$WORK/none" cancelled || fail "the cancel step needs a drill that started"
pass "the cancel step removes the containers and the network of its own drill only"

# A drill of an older Slipway pin takes no claim, but its label shows it.
docker run -d --name "$ID-old" --label "slipway.test=$ID" --label "slipway.drill=$ID-b" --entrypoint sleep "$PG_IMAGE" 60 >/dev/null
if WAIT=2 drill a prod old-pin; then fail "ran next to a drill of an older pin"; fi
cp "$WORK/log-a-prod" "$WORK/out"
says "Another scratch Postgres still runs on prod-1 after 20 minutes: $ID-old"
clean "a wait for an older pin"
pass "a drill waits for the scratch Postgres of an older pin"
