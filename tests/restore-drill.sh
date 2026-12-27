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
export REAL_DOCKER
# The workflow reaches the server over SSH. Here the server is this machine.
cat >"$WORK/bin/docker" <<'SHIM'
#!/usr/bin/env bash
unset DOCKER_HOST
[ -z "${FAKE_DOCKER_DOWN:-}" ] || { echo "Cannot connect to the Docker daemon" >&2; exit 1; }
exec "$REAL_DOCKER" "$@"
SHIM
printf '#!/bin/sh\nexit 0\n' >"$WORK/bin/ssh-keyscan"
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
printf '#!/bin/bash\nuntil pg_isready -q -h "$SCRATCH"; do sleep 0.1; done\n[ ! -e /tmp/broken ] || exit 1\nsleep 2\necho "Drill passed for $APP"\n' >"$WORK/drill.sh"
for app in "$ID-a" "$ID-b"; do
  docker create --name "$app-backup" --label "slipway.test=$ID" -e APP="$app" --entrypoint sleep "$PG_IMAGE" infinity >/dev/null
  docker cp -q "$WORK/drill.sh" "$app-backup:/drill.sh"
  docker start "$app-backup" >/dev/null
  docker exec -u root "$app-backup" chmod 0755 /drill.sh
done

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
if drill a prod broken; then fail "a broken drill passed"; fi
clean "a failed drill"
docker exec -u root "$ID-a-backup" rm /tmp/broken
if (export FAKE_DOCKER_DOWN=1; drill a prod down); then fail "a drill passed without a server"; fi
pass "a failed drill releases the claim and leaves nothing"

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

# A drill of an older Slipway pin takes no claim, but its label shows it.
docker run -d --name "$ID-old" --label "slipway.test=$ID" --label "slipway.drill=$ID-b" --entrypoint sleep "$PG_IMAGE" 60 >/dev/null
if WAIT=2 drill a prod old-pin; then fail "ran next to a drill of an older pin"; fi
cp "$WORK/log-a-prod" "$WORK/out"
says "Another scratch Postgres still runs on prod-1 after 20 minutes: $ID-old"
clean "a wait for an older pin"
pass "a drill waits for the scratch Postgres of an older pin"
