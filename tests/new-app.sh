#!/usr/bin/env bash
# Tests scripts/new-app.sh with a stub gh and a local git repo as Slipway, with
# no network. The files it writes go through the checks of deploy.yml, taken
# from that workflow itself. Needs git, jq, patch and ruby.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NEW="$ROOT/scripts/new-app.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok - $*"; }

git -c init.defaultBranch=main init -q "$WORK/upstream"
g() { git -C "$WORK/upstream" -c user.name=t -c user.email=t@example.com "$@"; }
# GitHub serves partial clones, so the test repo does too.
g config uploadpack.allowFilter true
g commit -q --allow-empty -m one
g tag -a v1.0.0 -m "release one"
SHA="$(g rev-parse HEAD)"

# gh answers from two files. Any other call of it, and any call of a tool that
# the script must not use, leaves a mark.
mkdir "$WORK/bin" "$WORK/tmp"
cat >"$WORK/bin/gh" <<SH
#!/bin/sh
# A test can change the target while the script waits for gh.
if [ -f "$WORK/plant" ]; then . "$WORK/plant"; fi
case "\$*" in
  "api repos/"*/actions/oidc/customization/sub) [ -f "$WORK/sub.json" ] && cat "$WORK/sub.json" ;;
  "api repos/"*) [ -f "$WORK/repo.json" ] && cat "$WORK/repo.json" ;;
  *) echo "gh \$*" >>"$WORK/forbidden"; exit 1 ;;
esac
SH
for tool in infisical kamal docker curl tailscale age-keygen; do
  printf '#!/bin/sh\necho "%s $*" >>"%s"\nexit 1\n' "$tool" "$WORK/forbidden" >"$WORK/bin/$tool"
done
chmod 0755 "$WORK/bin/"*
export PATH="$WORK/bin:$PATH" TMPDIR="$WORK/tmp"

# github VISIBILITY OWNER_TYPE: what the stub gh says about the service repo.
github() {
  jq -n --arg visibility "$1" --arg type "$2" '{id: 2002, name: "shop-api", visibility: $visibility,
    default_branch: "main", owner: {login: "Acme", id: 1001, type: $type}}' >"$WORK/repo.json"
  echo '{"use_default":true,"sub_claim_prefix":"repo:Acme@1001/shop-api@2002"}' >"$WORK/sub.json"
}
edit() { jq "$2" "$WORK/$1" >"$WORK/edited" && cat "$WORK/edited" >"$WORK/$1"; }

T="$WORK/target"
fresh() {
  rm -rf "$T"
  git -c init.defaultBranch=main init -q "$T"
  echo hello >"$T/README.md"
  github public Organization
}
# ls shows the mode and the owner, and cksum the text of each file.
snapshot() {
  (cd "$T" && find . -path ./.git -prune -o \( -type f -o -type l \) -exec ls -ln {} + | sort
    find . -path ./.git -prune -o -type f -exec cksum {} + | sort)
}

APP=shop-api
AGE="age1$(printf 'q%.0s' {1..58})"
flags() {
  FLAGS=(--target "$T" --repo acme/shop-api --hostname shop.example.net --server web-7
    --bucket-prefix acme-prod-backups --backup-account-id 0123456789abcdef0123456789abcdef
    --migrate-command "bin/rails db:migrate" --migrations-dir db/migrate
    --migrations-table schema_migrations --migrations-column version
    --slipway-repo Kit/slipway --slipway-ref v1.0.0
    --slipway-url "file://$WORK/upstream" --no-image-check)
}
flags
run() { "$NEW" "$APP" "${FLAGS[@]}" "$@" >"$WORK/out" 2>&1; }
says() { grep -qF -- "$1" "$WORK/out" || fail "no '$1' in: $(cat "$WORK/out")"; }
accepted() { run "$@" || fail "refused: $APP $*. $(cat "$WORK/out")"; }
refused() { # refused REASON new-app-arguments...: also checks that nothing was written
  local reason="$1" before; shift
  before="$(snapshot)"
  if run "$@"; then fail "accepted: $APP $*"; fi
  says "$reason"
  [ "$(snapshot)" = "$before" ] || fail "a refused run changed files: $APP $*"
}
has() { grep -qxF -- "$2" "$T/$1" || fail "$1 lacks the line: $2"; }

# step NAME: runs one step of the deploy workflow on the target, as Actions does.
step() {
  ruby -ryaml -e 'puts YAML.load_file(ARGV[0])["jobs"]["ship"]["steps"].find { |s| s["name"] == ARGV[1] }.fetch("run")' \
    "$ROOT/.github/workflows/deploy.yml" "$1" >"$WORK/step.sh"
  (cd "$T" && APP="$APP" APP_DIR=. DEPLOY_SHA="$SHA" GITHUB_REPOSITORY_OWNER=Acme REGISTRY=ghcr.io \
    bash --noprofile --norc -eo pipefail "$WORK/step.sh") >"$WORK/step.out" 2>&1
}
INPUTS="Check the inputs"
CHECK="Check the service and the image in config/deploy.yml"
input() { ruby -ryaml -e 'puts YAML.load_file(ARGV[0])["jobs"].values[0]["with"][ARGV[1]].inspect' "$T/.github/workflows/$1.yml" "$2"; }
# value FILE KEY...: the value at that path with its type, as Kamal's YAML reader sees it.
value() { ruby -ryaml -e 'v = YAML.load_file(ARGV[0]).dig(*ARGV[1..]); puts "#{v.class} #{v}"' "$T/$1" "${@:2}"; }
text() { [ "$(value "$1" "${@:3}")" = "String $2" ] || fail "$1 ${*:3} is $(value "$1" "${@:3}"), not the text $2"; }

# --- A dry run shows the files and writes nothing.
fresh
before="$(snapshot)"
accepted
[ "$(snapshot)" = "$before" ] || fail "a dry run changed files"
[ ! -e "$T/config" ] || fail "a dry run made a folder"
says "new: config/deploy.yml"
says "+service: shop-api"
says "+    uses: Kit/slipway/.github/workflows/deploy.yml@$SHA # v1.0.0"
says "Dry run."
pass "a dry run shows the pinned files and writes nothing"

# --- A write gives files that the deploy workflow accepts.
accepted --write
says "Written."
step "$INPUTS" || fail "deploy.yml refuses the inputs: $(cat "$WORK/step.out")"
step "$CHECK" || fail "deploy.yml refuses the config: $(cat "$WORK/step.out")"
for workflow in deploy rollback restore-drill; do
  [ "$(input "$workflow" app)" = '"shop-api"' ] || fail "$workflow.yml has app $(input "$workflow" app)"
  has ".github/workflows/$workflow.yml" "    uses: Kit/slipway/.github/workflows/$workflow.yml@$SHA # v1.0.0"
done
[ "$(input deploy app_url)" = '"https://shop.example.net"' ] || fail "wrong app_url in deploy.yml"
[ "$(input deploy attest)" = true ] || fail "a public repo did not get attest: true"
[ "$(input rollback app_url)" = '"https://shop.example.net"' ] || fail "wrong app_url in rollback.yml"
[ "$(input rollback migrations_dir)" = '"db/migrate"' ] || fail "wrong migrations_dir"
[ "$(input rollback host)" = '"web-7"' ] || fail "wrong host in rollback.yml"
[ "$(input restore-drill host)" = '"web-7"' ] || fail "wrong host in restore-drill.yml"
has config/deploy.yml "image: acme/shop-api"
has config/deploy.yml "  username: Acme"
has config/deploy.yml "  host: shop.example.net"
has config/deploy.yml "    host: web-7"
has config/deploy.yml "    image: ghcr.io/kit/slipway-backup:$SHA"
has config/deploy.yml "        R2_BUCKET: acme-prod-backups-shop-api"
has config/deploy.yml "        MIGRATIONS_SCHEMA: public"
has config/deploy.yml "        MIGRATIONS_TABLE: schema_migrations"
has config/deploy.yml "        MIGRATIONS_COLUMN: version"
has config/deploy.yml "        RCLONE_CONFIG_R2_ENDPOINT: https://0123456789abcdef0123456789abcdef.r2.cloudflarestorage.com"
has .kamal/hooks/pre-deploy 'migrate_command="bin/rails db:migrate"'
[ -x "$T/.kamal/hooks/pre-deploy" ] || fail "the hook is not executable"
bash -n "$T/.kamal/hooks/pre-deploy" || fail "the hook is not a valid script"
[ "$(git -C "$T" status --porcelain -uall | grep -vc README.md)" -eq "$(git -C "$ROOT/templates/service" ls-files | wc -l)" ] \
  || fail "wrong set of files: $(git -C "$T" status --porcelain -uall)"
pass "a write gives files that pass the checks of deploy.yml, with the same app in every workflow"

# --- Only the age key is left, and the script says so.
says "Left for you: config/deploy.yml: <age-public-key>"
says "Create the age key pair for this app (step 7)"
left="$(cd "$T" && grep -rnE '<(app|owner|full-sha|sha|project|backup-account-id|migrate-command|migrations-dir)>|prod-1|example\.com' .github .kamal config \
  | grep -vE ':[0-9]+: *#' || true)"
[ -z "$left" ] || fail "placeholders left: $left"
pass "no placeholder is left but the age key, and the script reports that one"

# --- The entry for the infra repo.
awk '/^\{$/{f=1} f{print} /^\}$/{f=0}' "$WORK/out" >"$WORK/entry"
jq -e '. == {name: "shop-api", hostname: "shop.example.net", server: "web-7", repo: "Acme@1001/shop-api@2002", ci_enabled: true}' \
  "$WORK/entry" >/dev/null || fail "wrong entry: $(cat "$WORK/entry")"
[ "$(jq -c 'keys' "$WORK/entry")" = "$(jq -c '.apps[0] | keys' "$ROOT/infra/envs/prod/apps.auto.tfvars.json.example")" ] \
  || fail "the entry has other fields than apps.auto.tfvars.json.example"
pass "the entry has the fields of the example and the immutable IDs"

# --- A second run changes nothing.
before="$(snapshot)"
for mode in "" --write; do
  accepted ${mode:+"$mode"}
  says "Nothing to change."
  [ "$(snapshot)" = "$before" ] || fail "a second run changed files"
done
chmod 0644 "$T/.kamal/hooks/pre-deploy"
accepted --write
[ "$(snapshot)" = "$before" ] || fail "a run did not make the hook executable again"
pass "a second run changes nothing, and a lost executable bit comes back"

# --- An existing file that differs.
refused "exist and differ: config/deploy.yml" --write --age-recipient "$AGE"
refused "exist and differ: config/deploy.yml" --age-recipient "$AGE"
accepted --write --overwrite --age-recipient "$AGE"
has config/deploy.yml "        AGE_RECIPIENT: $AGE"
if grep -q "Left for you" "$WORK/out"; then fail "reports a placeholder that it filled"; fi
# A second pair would not fit the key in the files.
says "create no other"
if grep -q "Create the age key pair" "$WORK/out"; then fail "tells the owner to create a second age key pair"; fi
fresh
mkdir "$T/config"
echo "mine: true" >"$T/config/deploy.yml"
refused "exist and differ: config/deploy.yml" --write
pass "an existing file stays unless --overwrite is set"

# --- Names. The deploy workflow must refuse what the shared rule refuses.
fresh
for APP in Shop 1shop shop_api "shop api" -shop aaaaaaaaaabbbbbbbbbbccccccccccddddddddddx; do
  if step "$INPUTS"; then fail "deploy.yml accepts the name $APP"; fi
  # A leading dash is a flag, so it stops earlier with another text.
  if [ "$APP" = -shop ]; then refused "Unknown flag"; else refused "APP must be lowercase"; fi
done
for APP in shop-app shop-owner shop-backup; do
  if step "$INPUTS"; then fail "deploy.yml accepts the name $APP"; fi
  refused "must not end in -app, -owner or -backup"
done
for APP in pg pg-data postgres template1; do refused "is a name that Postgres reserves"; done
for APP in infra infra-plan infisical platform platform-db platform-otel kamal-proxy; do refused "$APP is taken"; done
for APP in slipway-platform slipway-infra-apply slipway-drill-claim; do refused "start with slipway- are taken"; done
if "$NEW" infra >"$WORK/out" 2>&1; then fail "accepted a bad name without flags"; fi
says "infra is taken"
# YAML reads a bare no as false.
for APP in app shop-app-api platform-tools no; do
  step "$INPUTS" || fail "deploy.yml refuses the name $APP"
  fresh
  accepted --write
  step "$CHECK" || fail "deploy.yml refuses the config of $APP: $(cat "$WORK/step.out")"
  [ "$(input rollback app)" = "\"$APP\"" ] || fail "rollback.yml has app $(input rollback app), not $APP"
  text config/deploy.yml "$APP" service
  text config/deploy.yml "$APP" env clear OTEL_SERVICE_NAME
  text config/deploy.yml "$APP" accessories backup env clear APP
done
APP=shop-api
pass "bad, reserved and platform names are refused before anything else, and deploy.yml agrees"

# --- IDs.
fresh
for change in 'del(.id)' 'del(.owner.id)' '.id = "*"' '.owner.login = "*"'; do
  github public Organization
  edit repo.json "$change"
  refused "gave no owner ID or repo ID" --write
done
github public Organization
edit repo.json '.name = "renamed"'
refused "GitHub calls acme/shop-api now Acme/renamed" --write
rm "$WORK/repo.json"
refused "gh cannot read acme/shop-api" --write
github public Organization
for prefix in repo:Acme/shop-api repo:Acme@1001/shop-api@20022; do
  echo "{\"sub_claim_prefix\":\"$prefix\"}" >"$WORK/sub.json"
  refused "Turn on the immutable subject first" --write
done
rm "$WORK/sub.json"
accepted
says "could not read the OIDC subject prefix"
pass "a repo without IDs, a renamed repo and an OIDC subject without IDs are refused"

# --- attest.
fresh
github private User
accepted --write
[ "$(input deploy attest)" = false ] || fail "a private repo of a personal account did not get attest: false"
fresh
for visibility in private internal unheard-of; do
  github "$visibility" Organization
  refused "Pass --attest true if it is" --write
done
edit repo.json 'del(.visibility)'
refused "Pass --attest true if it is" --write
github private Organization
accepted --write --attest false
[ "$(input deploy attest)" = false ] || fail "--attest false did not count"
accepted --write --overwrite --attest true
[ "$(input deploy attest)" = true ] || fail "--attest true did not count"
pass "attest follows the visibility, and the script asks when it cannot tell"

# --- Targets.
fresh
rm -rf "$T/.git"
refused "is not a git checkout" --write
rm -rf "$T"
if run --write; then fail "accepted a target that does not exist"; fi
says "No such folder"
fresh
mkdir "$T/sub"
flags; FLAGS[1]="$T/sub"
refused "is not the top folder" --write
flags
# A hook exports GIT_DIR. It must not make another folder pass.
rm -rf "$T/.git"
if GIT_DIR="$WORK/upstream/.git" run --write; then fail "GIT_DIR made a plain folder pass"; fi
says "is not a git checkout"
pass "a target that is not the top folder of a git checkout is refused"

# --- Symlinks. --overwrite must not open them either.
mkdir -p "$WORK/outside/workflows"
echo outside >"$WORK/outside/deploy.yml"
for link in .github .github/workflows .kamal/hooks config config/deploy.yml .kamal/secrets; do
  for to in "$WORK/outside" "$WORK/outside/deploy.yml" "$WORK/outside/missing"; do
    fresh
    mkdir -p "$(dirname "$T/$link")"
    ln -s "$to" "$T/$link"
    refused "$link is a symlink" --write --overwrite
  done
done
[ "$(cat "$WORK/outside/deploy.yml")" = outside ] || fail "wrote through a symlink"
[ "$(find "$WORK/outside" -type f | wc -l)" -eq 1 ] || fail "wrote into a folder outside the target"
fresh
mkdir "$T/config"
ln "$WORK/outside/deploy.yml" "$T/config/deploy.yml"
accepted --write --overwrite
[ "$(cat "$WORK/outside/deploy.yml")" = outside ] || fail "wrote through a hard link"
# gh runs between the first check and the write. A link that appears then must stop the run.
fresh
echo "[ -L '$T/config' ] || ln -s '$WORK/outside' '$T/config'" >"$WORK/plant"
if run --write --overwrite; then fail "wrote after a symlink appeared"; fi
rm "$WORK/plant"
says "config is a symlink"
[ "$(cat "$WORK/outside/deploy.yml")" = outside ] || fail "wrote through a symlink that appeared late"
[ "$(find "$WORK/outside" -type f | wc -l)" -eq 1 ] || fail "wrote into a folder outside the target through a late symlink"
pass "a symlink in the target is refused, also a late one, and nothing outside the target changes"

# --- A target whose name resolves to another folder.
fresh
NL="$T"$'\n'
git -c init.defaultBranch=main init -q "$NL"
FLAGS[1]="$NL"
if run --write; then fail "accepted a target with a newline in its name"; fi
says "control character"
rm -rf "$NL"
mkdir -p "$WORK/far/sub"
ln -s "$WORK/far/sub" "$T/link"
FLAGS[1]="$T/link/.."
if run --write; then fail "took link/.. for the folder that holds the link"; fi
says "is not a git checkout"
flags
[ ! -e "$T/config" ] && [ ! -e "$WORK/far/config" ] || fail "wrote into a folder that the target did not name"
pass "a target is the folder that its name reaches on disk"

# --- The text of a file that exists. It can be a secret.
fresh
mkdir "$T/.kamal"
echo "TOKEN=canary-4711" >"$T/.kamal/secrets"
for mode in "" --overwrite; do
  run ${mode:+"$mode"} || true
  if grep -q canary-4711 "$WORK/out"; then fail "a dry run printed the text of a file that exists"; fi
done
says "leaves out the text of a file that exists"
pass "a dry run never prints the text of a file that exists"

# --- An owner and a host name that YAML reads as another type.
for login in no 123; do
  fresh
  edit repo.json ".owner.login = \"$login\""
  echo "{\"sub_claim_prefix\":\"repo:$login@1001/shop-api@2002\"}" >"$WORK/sub.json"
  accepted --write --repo "$login/shop-api" --hostname 1.e-3
  text config/deploy.yml "$login" registry username
  text config/deploy.yml "$login/shop-api" image
  text config/deploy.yml 1.e-3 proxy host
done
pass "an owner and a host name stay text in the YAML"

# --- Flags.
fresh
for ((i = 0; i < 24; i += 2)); do
  flags
  name="${FLAGS[i]}"
  unset "FLAGS[i]" "FLAGS[i+1]"
  refused "missing: $name." --write
done
flags
bad() { refused "$1 must" --write "$@"; }
bad --hostname https://shop.example.net
bad --hostname shop
bad --server 'web 7'
bad --backup-account-id 123
bad --migrations-dir ../db
bad --migrations-dir /db
# The rollback guard refuses the top folder, so these would fail every rollback.
for folder in . ./db db/ db/./migrate db//migrate; do bad --migrations-dir "$folder"; done
for ref in 'v1&x' 'v1#x' '-v1'; do bad --slipway-ref "$ref"; done
bad --migrations-table public.schema_migrations
bad --migrations-column 'id; x'
bad --attest maybe
# shellcheck disable=SC2016 # the script must see the text as it is
for command in 'a "b"' 'a $(b)' 'a && b' 'a\b' $'a\nb'; do bad --migrate-command "$command"; done
refused "The bucket would be" --write --bucket-prefix Acme
SECRET="AGE-SECRET-KEY-1TESTONLY"
refused "must be the public key" --write --age-recipient "$SECRET"
if grep -q "$SECRET" "$WORK/out"; then fail "the output repeats a secret key"; fi
pass "a missing flag and a bad value are refused"

# --- The pin.
refused "Cannot resolve v9.9.9" --write --slipway-ref v9.9.9
fresh
mkdir -p "$T/.github/workflows"
echo "    uses: Kit/slipway/.github/workflows/infra.yml@<full-sha>" >"$T/.github/workflows/other.yml"
before="$(cksum "$T/.github/workflows/other.yml")"
accepted --write --slipway-repo Kit/my-fork
has .github/workflows/deploy.yml "    uses: Kit/my-fork/.github/workflows/deploy.yml@$SHA # v1.0.0"
has config/deploy.yml "    image: ghcr.io/kit/my-fork-backup:$SHA"
[ "$(cksum "$T/.github/workflows/other.yml")" = "$before" ] || fail "changed a file that it did not copy"
pass "a pin that fails writes nothing, a renamed fork works and other files stay"

[ ! -e "$WORK/forbidden" ] || fail "called a tool that it must not use: $(cat "$WORK/forbidden")"
[ -z "$(ls -A "$TMPDIR")" ] || fail "temp files left behind: $(ls -A "$TMPDIR")"
[ -z "$(find "$T" -name '*.yml.*')" ] || fail "temp files left in the target"
pass "no other tool ran and no temp file is left"

echo "all new-app tests passed"
