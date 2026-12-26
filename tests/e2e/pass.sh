#!/usr/bin/env bash
# Runs inside the runner container that tests/e2e/run.sh starts. /slipway is
# the checkout, read-only. /w is the work folder.
set -euo pipefail

REG=registry.e2e.test:5500
BACKUP_IMAGE="$REG/e2e/slipway-backup:1111111111111111111111111111111111111111"
PG_IMAGE="$(grep -m1 -oE 'postgres:[0-9][^ ]*@sha256:[0-9a-f]{64}' /slipway/images/backup/Dockerfile)"
SERVER=ssh://deploy@prod-1
LOG=/w/log
S3="http://$HOST_IP:9000" PINGS="http://$HOST_IP:9100"
export BUNDLE_GEMFILE=/w/.slipway/kamal/Gemfile BUNDLE_PATH=/gems BUNDLE_FROZEN=true
export PATH="/w/bin:$PATH"

ok() { echo "ok   - $*"; }
bug() { echo "BUG  - $*"; }
fail() { echo "FAIL - $*" >&2; exit 1; }
# Sets rc. bash ignores set -e in a command that sits left of || or in an if,
# so the subshell runs on its own line. Never call this in a condition.
try() { # try NAME CMD...
  local name="$1"; shift
  set +e
  ( set -e; "$@" ) >"$LOG/$name.log" 2>&1
  rc=$?
  set -e
}
timed() { # timed NAME CMD...: stops the pass on a failure
  local from
  from="$(date +%s%N)"
  try "$@"
  [ "$rc" -eq 0 ] || { tail -25 "$LOG/$1.log" >&2; fail "$1. The full log is $1.log."; }
  printf 'ok   - %-22s %s ms\n' "$1" "$(( ($(date +%s%N) - from) / 1000000 ))"
}
live() { curl -fsS -m 5 "https://$1.e2e.test/version.json" | jq -r .sha; }

# --- The runner itself.
setup() {
  cp /w/pki/ca.crt /usr/local/share/ca-certificates/e2e.crt
  update-ca-certificates
  mkdir -p "/etc/docker/certs.d/$REG" /w/bin /w/.slipway
  cp /w/pki/ca.crt "/etc/docker/certs.d/$REG/"
  install -d -m 0700 ~/.ssh
  install -m 0600 /w/keys/id_ed25519 ~/.ssh/
  ssh-keyscan -T 15 prod-1 >>~/.ssh/known_hosts
  cp -R /slipway/kamal /w/.slipway/
  ln -s /slipway/tests/e2e/gh /w/bin/gh
  # shellcheck disable=SC2016 # $@ belongs to the wrapper
  printf '#!/bin/sh\nexec bundle exec kamal "$@"\n' >/w/bin/kamal
  chmod +x /w/bin/kamal
  git config --global user.name e2e
  git config --global user.email e2e@e2e.test
  git config --global init.defaultBranch main
  git config --global --add safe.directory '*'
  for _ in $(seq 1 30); do docker info >/dev/null 2>&1 && break; sleep 1; done
  docker load -i /w/backup-image.tar
  docker login "$REG" -u e2e --password-stdin <<<e2epassword
  docker tag slipway-e2e-backup:local "$BACKUP_IMAGE"
  docker push "$BACKUP_IMAGE"
  docker pull "$PG_IMAGE"
  bundle install
  [ "$(kamal version)" = 2.13.0 ]
}

# --- Throwaway secrets, in place of Infisical.
write_env() { # write_env APP
  local app="$1" db="${1//-/_}" q='uselibpqcompat=true&sslmode=require'
  url() { echo "postgres://${db}_$1:$(openssl rand -hex 32)@platform-db:5432/$db?$2"; }
  {
    echo "export KAMAL_REGISTRY_PASSWORD=e2epassword"
    # node-postgres reads sslmode=require as verify-full without the first parameter.
    echo "export DATABASE_URL='$(url app "$q")'"
    echo "export MIGRATE_DATABASE_URL='$(url owner "$q")'"
    echo "export BACKUP_DATABASE_URL='$(url backup sslmode=require)'"
    echo "export RCLONE_CONFIG_R2_ACCESS_KEY_ID=e2ekey RCLONE_CONFIG_R2_SECRET_ACCESS_KEY=$(cat /w/pki/s3-secret)"
    echo "export HC_PING_URL=$PINGS/ping-$app HC_DRILL_URL=$PINGS/drill-$app"
    echo "export CLOUDFLARE_ORIGIN_CERT=\"\$(cat /w/pki/$app.e2e.test.crt)\""
    echo "export CLOUDFLARE_ORIGIN_KEY=\"\$(cat /w/pki/$app.e2e.test.key)\""
  } >"/w/$app.env"
}
with_env() ( # with_env APP CMD...: stands in for `infisical run --`
  # shellcheck disable=SC1090 # written above
  . "/w/$1.env"; shift; "$@"
)

# --- Platform, README "Set up the platform once", steps 25 and 26.
render_platform() {
  cp -R /slipway/templates/platform /w/platform
  sed -i -e 's/<owner>/e2e/' -e "s/server: ghcr.io/server: $REG/" \
    -e "s#OTEL_BACKEND_ENDPOINT: .*#OTEL_BACKEND_ENDPOINT: $PINGS/otlp#" /w/platform/config/deploy.yml
  if [ ! -e /w/platform/.kamal/secrets-common ] && [ ! -e /w/platform/.kamal/secrets.prod-1 ]; then
    bug "templates/platform/.kamal/secrets: Kamal ignores this name with -d <server>. The pass renames it to secrets-common."
    mv /w/platform/.kamal/secrets /w/platform/.kamal/secrets-common
  fi
  (cd /w/platform && git init -q . && git add -A && git commit -qm platform)
  echo "export KAMAL_REGISTRY_PASSWORD=e2epassword POSTGRES_PASSWORD=$(openssl rand -hex 32) OTEL_BACKEND_USER=u OTEL_BACKEND_TOKEN=t" >/w/platform.env
}
boot_platform() {
  (cd /w/platform && with_env platform kamal accessory boot all -d prod-1)
  for _ in $(seq 1 60); do
    [ "$(DOCKER_HOST=$SERVER docker logs platform-db 2>&1 | grep -c 'ready to accept connections')" -ge 2 ] && return 0
    sleep 1
  done
  return 1
}
psql_as() { # psql_as URL SQL: from a new container on the kamal network
  DOCKER_HOST=$SERVER docker run --rm --network kamal --entrypoint psql "$BACKUP_IMAGE" "$1" -XAtc "$2" 2>&1
}
super() { DOCKER_HOST=$SERVER docker exec -i -u postgres platform-db psql -XAt -v ON_ERROR_STOP=1 "$@"; }
check_platform() {
  local pw out
  pw="$(with_env platform printenv POSTGRES_PASSWORD)"
  DOCKER_HOST=$SERVER docker pull -q "$BACKUP_IMAGE" >/dev/null
  out="$(psql_as "postgres://postgres:$pw@platform-db:5432/postgres?sslmode=require" 'select 1' || true)"
  [[ "$out" == *"rejects connection"* ]] || fail "the superuser login over the network gave: $out"
  [ "$(super -c 'show ssl')" = on ] || fail "TLS is off"
  ok "TLS is on, and pg_hba.conf rejects the superuser over the network"
}

# --- One app, README "Adopt Slipway in a new service".
render_app() { # render_app APP
  local app="$1" dir="/w/svc-$1" key
  key="$(sed -n 's/^# public key: //p' "/w/keys/$app-age.txt")"
  cp -R /slipway/tests/e2e/app "$dir"
  cp -R /slipway/templates/service/.github /slipway/templates/service/.kamal /slipway/templates/service/config "$dir/"
  sed -i -e "s/<app>.example.com/$app.e2e.test/g; s/<app>/$app/g; s/<owner>/e2e/g; s/<project>/e2e/; s/<age-public-key>/$key/" \
    -e "s#image: ghcr.io/.*slipway-backup:.*#image: $BACKUP_IMAGE#; s#server: ghcr.io#server: $REG#" \
    -e "s#https://<backup-account-id>.r2.cloudflarestorage.com#$S3#" "$dir/config/deploy.yml"
  sed -i 's/<migrate-command>/node migrate.js/' "$dir/.kamal/hooks/pre-deploy"
  printf 'node_modules\n.git\n.slipway\n' >"$dir/.dockerignore"
  echo .slipway >"$dir/.gitignore"
  mkdir "$dir/.slipway"
  ln -s /slipway/scripts "$dir/.slipway/scripts"
  (cd "$dir" && git init -q . && git add -A && git commit -qm "first commit")
}
make_database() { DOCKER_HOST=$SERVER with_env "$1" /slipway/scripts/app-database.sh "$1"; }
boot_backup() { (cd "/w/svc-$1" && with_env "$1" kamal accessory boot backup); }

# Runs the run block of one workflow step, as GitHub does.
step() { # step WORKFLOW NAME
  local file
  file="$(mktemp)"
  ruby /slipway/tests/e2e/step.rb "$1" "$2" >"$file"
  echo "== $1: $2"
  set -a
  # shellcheck disable=SC1090 # the env that earlier steps wrote
  . "$GITHUB_ENV"
  set +a
  bash --noprofile --norc -eo pipefail "$file"
}
start_job() { # start_job APP: the env of a fresh job
  cd "/w/svc-$1"
  GITHUB_ENV="$(mktemp)" GITHUB_OUTPUT="$(mktemp)" RUNNER_TEMP="$(mktemp -d)"
  export GITHUB_ENV GITHUB_OUTPUT RUNNER_TEMP APP="$1" APP_DIR=. APP_URL="https://$1.e2e.test"
}
deploy() ( # deploy APP SHA FIRST_DEPLOY [unlabeled]
  set -e
  start_job "$1"
  git checkout -q "$2"
  export DEPLOY_SHA="$2" FIRST_DEPLOY="$3" APP_PORT=3000 DEFAULT_BRANCH=main
  export GITHUB_SERVER_URL=https://git.e2e.test GITHUB_REPOSITORY="e2e/$1"
  step deploy "Check the inputs"
  step deploy "Check that app is the Kamal service name"
  step deploy "Check that the commit is on the default branch"
  step deploy "Skip if production already runs a newer commit"
  if grep -qx skip=true "$GITHUB_OUTPUT"; then echo SKIPPED; exit 0; fi
  # The workflow names ghcr.io in the step that also logs in, so this is by hand.
  export IMAGE="$REG/e2e/$1:$2" IMAGE_NAME="$REG/e2e/$1"
  docker rm -fv smoke-db >/dev/null 2>&1 || true
  docker run -d --name smoke-db -p 5432:5432 -e POSTGRES_PASSWORD=smoke "$PG_IMAGE" >/dev/null
  for _ in $(seq 1 30); do docker exec smoke-db pg_isready -q -h 127.0.0.1 -U postgres && break; sleep 1; done
  if [ "${4:-}" = unlabeled ]; then
    docker build --build-arg GIT_SHA="$2" -t "$IMAGE" .
  else
    step deploy "Build once, tagged by commit"
  fi
  step deploy "Smoke-test the exact image"
  step deploy "Push the tested image"
  with_env "$1" step deploy "Deploy the tested image"
  step deploy "Prove the SHA is live on the public URL"
)
rollback() ( # rollback APP SHA
  set -e
  start_job "$1"
  git checkout -q main
  export TARGET="$2" CONFIRM="$1" HOST=prod-1 SSH_USER=deploy
  export MIGRATIONS_DIR=migrations MARKER='-- contract:' CONFIRM_UNAPPLIED=false
  step rollback "Check the request"
  step rollback "Read the live schema version"
  step rollback "Refuse to cross a migration that can break the old code"
  with_env "$1" step rollback "Roll back to the image already on the server"
  step rollback "Prove the SHA is live on the public URL"
)
backup() { DOCKER_HOST=$SERVER docker exec -e BACKUP_JITTER_SECONDS=0 "$1-backup" /backup.sh; }
drill() ( # drill APP
  set -e
  start_job "$1"
  export HOST=prod-1 SSH_USER=deploy SCRATCH_IMAGE="$PG_IMAGE" SCRATCH_MEMORY=512m SCRATCH_CPUS=1
  export MAX_DUMP_AGE_HOURS=26 GITHUB_RUN_ID="$RANDOM" GITHUB_RUN_ATTEMPT=1
  step restore-drill "Check the inputs"
  AGE_IDENTITY="$(grep '^AGE-SECRET-KEY' "/w/keys/$1-age.txt")"
  export AGE_IDENTITY
  step restore-drill "Restore the newest dump into a scratch database"
)
code() { curl -s -m 5 -o /dev/null -w '%{http_code}' "https://$1.e2e.test/version.json" || true; }

# docs/restore.md, by hand. Steps 9 and 12 differ from the document. The README of this folder tells why.
restore() ( # restore APP SHA
  set -eo pipefail
  APP="$1" DB="${1//-/_}" sha="$2"
  export DOCKER_HOST=$SERVER
  cd "/w/svc-$APP"
  AGE_IDENTITY="$(grep '^AGE-SECRET-KEY' "/w/keys/$APP-age.txt")"
  bucket() { docker exec "$APP-backup" sh -c "rclone $1 \"r2:\$R2_BUCKET/$APP/$2\""; }
  KEY="$(bucket 'lsf --include *.dump.age' '' | sort | tail -n 1)"
  KEY="${KEY%.dump.age}"
  super -c "CREATE DATABASE \"${DB}_restore\" OWNER \"${DB}_owner\""
  # The age of the backup image. An older age cannot read the post-quantum keys that age 1.4 makes.
  bucket cat "$KEY.dump.age" | /w/bin/age -d -i <(printf '%s\n' "$AGE_IDENTITY") \
    | docker exec -i -u postgres platform-db pg_restore -d "${DB}_restore" --no-owner --role="${DB}_owner" --exit-on-error
  # shellcheck disable=SC2016 # the backup container expands these
  docker exec "$APP-backup" sh -c 'cat /migration.sql; sed "/^.ir /d" /receipt.sql' \
    | super -d "${DB}_restore" -v mschema=public -v mtable=schema_migrations -v mcol=id -f - >"$LOG/restored.txt"
  bucket cat "$KEY.receipt.txt" >"$LOG/expected.txt"
  diff "$LOG/expected.txt" "$LOG/restored.txt"
  with_env "$APP" kamal app maintenance
  docker ps -q --filter "label=service=$APP" --filter label=role | xargs docker stop
  [ "$(code "$APP")" = 503 ]
  super -d postgres <<SQL
SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$DB' AND pid <> pg_backend_pid();
ALTER DATABASE "$DB" RENAME TO "${DB}_old";
ALTER DATABASE "${DB}_restore" RENAME TO "$DB";
SQL
  with_env "$APP" /slipway/scripts/app-database.sh "$APP"
  with_env "$APP" kamal app boot --version="$sha"
  with_env "$APP" kamal app live
)

# --- The pass.
timed setup setup
docker create --name age slipway-e2e-backup:local >/dev/null
docker cp -q age:/usr/local/bin/age /w/bin/age
docker rm age >/dev/null
render_platform
timed platform-boot boot_platform
check_platform
for app in shop-api blog; do write_env "$app"; render_app "$app"; done

timed shop-database make_database shop-api
timed shop-backup-boot boot_backup shop-api
one="$(git -C /w/svc-shop-api rev-parse HEAD)"
try unlabeled deploy shop-api "$one" true unlabeled
[ "$rc" -ne 0 ] || fail "Kamal took an image without the service label"
grep -q "missing the 'service' label" "$LOG/unlabeled.log" || fail "the deploy without a label failed for another reason. See unlabeled.log."
ok "Kamal refuses an image without the service label"
timed first-deploy deploy shop-api "$one" true

echo 'ALTER TABLE items ADD COLUMN note text;' >/w/svc-shop-api/migrations/003_note.sql
git -C /w/svc-shop-api checkout -q main
git -C /w/svc-shop-api add -A
git -C /w/svc-shop-api commit -qm "expand: items.note"
two="$(git -C /w/svc-shop-api rev-parse HEAD)"
timed second-deploy deploy shop-api "$two" false
timed stale-deploy deploy shop-api "$one" false
grep -qx SKIPPED "$LOG/stale-deploy.log" || fail "a deploy of an older commit was not skipped"
from="$(ssh deploy@prod-1 date +%s)"
timed rollback rollback shop-api "$one"
# The hook starts a container of its own when it migrates. Kamal hides what a hook prints.
# shellcheck disable=SC2029 # $from expands here on purpose
others="$(ssh deploy@prod-1 "docker events --since $from --until \$(date +%s) --filter type=container --filter event=create --format '{{.Actor.Attributes.name}}'" | grep -v '^shop-api-web-' || true)"
[ -z "$others" ] || fail "the rollback also started $others, so the hook migrated"
ok "the hook runs no migration on a rollback"
[ "$(live shop-api)" = "$one" ] || fail "the rollback did not bring back $one"

timed backup backup shop-api
timed drill drill shop-api
super -d shop_api -c 'TRUNCATE items' >/dev/null
[ "$(curl -fsS https://shop-api.e2e.test/count)" = 0 ] || fail "the damage did not show"
timed restore restore shop-api "$one"
[ "$(curl -fsS https://shop-api.e2e.test/count)" = 1000 ] || fail "the restored table has the wrong row count"
curl -fsS https://shop-api.e2e.test/add >/dev/null || fail "shop_api_app cannot write after the restore"
ok "after the restore, shop_api_app reads and writes"

timed blog-database make_database blog
timed blog-backup-boot boot_backup blog
timed blog-deploy deploy blog "$(git -C /w/svc-blog rev-parse HEAD)" true
for app in shop-api blog; do timed "$app-backup-again" backup "$app"; done
timed blog-drill drill blog
[ "$(live shop-api)" = "$one" ] || fail "the second app changed the first"
for pair in "shop-api blog" "blog shop_api"; do
  read -r app other <<<"$pair"
  for var in DATABASE_URL MIGRATE_DATABASE_URL BACKUP_DATABASE_URL; do
    url="$(with_env "$app" printenv "$var")"
    base="${url%%\?*}"
    [ "$(psql_as "$base?sslmode=require" 'select 1')" = 1 ] || fail "$app $var cannot log in to its own database"
    out="$(psql_as "${base%/*}/$other?sslmode=require" 'select 1' || true)"
    [[ "$out" == *"no pg_hba.conf entry"* ]] || fail "$app $var got into $other: $out"
  done
done
ok "no role of one app can log in to the database of the other"
echo "The pass is complete."
