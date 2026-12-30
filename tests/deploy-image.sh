#!/usr/bin/env bash
# Runs the image steps of .github/workflows/deploy.yml, taken from the file
# itself, against a local registry. Also runs the live check of rollback.yml and
# the pre-deploy hook of the service template. gh and Kamal are stand-ins.
# Needs Docker, yq 4, jq, curl, ruby and python3.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEPLOY="$ROOT/.github/workflows/deploy.yml"
ROLLBACK="$ROOT/.github/workflows/rollback.yml"
HOOK="$ROOT/templates/service/.kamal/hooks/pre-deploy"
WORKFLOW="$DEPLOY"
REGISTRY_IMAGE=registry:2.8.3@sha256:a3d8aaa63ed8681a604f1dea0aa03f100d5895b6a58ace528858a7b332415373
WORK="$(mktemp -d)"
NAME="slipway-deploy-test-$$"
SERVER=""
cleanup() {
  [ -z "$SERVER" ] || kill "$SERVER" 2>/dev/null || true
  docker rm -fv "$NAME" >/dev/null 2>&1 || true
  docker images -q --filter "label=slipway.test=$NAME" | sort -u | xargs docker rmi -f >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; [ ! -f "$WORK/out" ] || cat "$WORK/out" >&2; exit 1; }
pass() { echo "ok - $*"; }

mkdir -p "$WORK/bin" "$WORK/app/config"
REAL_CURL="$(command -v curl)" REAL_DOCKER="$(command -v docker)" REAL_RUBY="$(command -v ruby)"
export REAL_CURL REAL_DOCKER REAL_RUBY WORK

# The registry has no TLS and no token service, so this stands in for both.
# FAKE_STATUS and FAKE_TOKEN=refused play a registry that misbehaves.
cat >"$WORK/bin/curl" <<'SHIM'
#!/usr/bin/env bash
args=()
for arg in "$@"; do
  case "$arg" in
    https://*/token\?*)
      [ "${FAKE_TOKEN:-}" != refused ] || { echo "curl: (22) 403" >&2; exit 22; }
      echo '{"token":"test"}'; exit 0 ;;
    https://*/manifests/*)
      [ -z "${FAKE_STATUS:-}" ] || { echo "$FAKE_STATUS "; exit 0; }
      arg="http://${arg#https://}" ;;
    # The backoff would only slow the test down.
    --retry) arg=--retry-delay ;;
  esac
  args+=("$arg")
done
exec "$REAL_CURL" "${args[@]}"
SHIM
# The smoke test talks to a local server, so its container is not needed.
# FAKE_REMOTE is the digest that the registry reports. DROP_LABEL plays a
# BuildKit frontend that ignores one --label.
cat >"$WORK/bin/docker" <<'SHIM'
#!/usr/bin/env bash
case "$1" in
  run) printf '%s\n' "$*" >"$WORK/docker-run"; echo "${DOCKER_HOST:-}" >"$WORK/docker-host"; exit 0 ;;
  rm) [ -z "${FAKE_RM:-}" ] || { echo "cannot remove container" >&2; exit 1; }; exit 0 ;;
  logs | login) exit 0 ;;
  buildx) [ -z "${FAKE_REMOTE:-}" ] || { echo "{\"digest\":\"$FAKE_REMOTE\"}"; exit 0; } ;;
  build)
    if [ -n "${DROP_LABEL:-}" ]; then
      args=()
      while [ $# -gt 0 ]; do [[ "$1 ${2:-}" != "--label $DROP_LABEL="* ]] || { shift 2; continue; }; args+=("$1"); shift; done
      set -- "${args[@]}"
    fi ;;
esac
exec "$REAL_DOCKER" "$@"
SHIM
cat >"$WORK/bin/gh" <<'SHIM'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$WORK/gh-args"
[ -z "${FAKE_GH:-}" ] || { echo "gh: no matching attestation" >&2; exit 1; }
# NO_SBOM plays an image with provenance only.
case "$*" in *spdx*) [ -z "${NO_SBOM:-}" ] || { echo "gh: no matching attestation" >&2; exit 1; } ;; esac
SHIM
# kamal.yml has the form that Kamal 2.13.0 prints for `kamal config`.
cat >"$WORK/bin/bundle" <<'SHIM'
#!/usr/bin/env bash
case "$*" in
  "exec kamal config --version=$DEPLOY_SHA") cat "$WORK/kamal.yml" ;;
  "exec kamal deploy "*) echo "$*" >"$WORK/deployed" ;;
  *) echo "unexpected: bundle $*" >&2; exit 1 ;;
esac
SHIM
cat >"$WORK/bin/ruby" <<'SHIM'
#!/usr/bin/env bash
case "$*" in *activate_bin_path*) printf '%s\n' "$@" >"$WORK/kamal-args"; exec cat "$WORK/kamal.yml" ;; esac
exec "$REAL_RUBY" "$@"
SHIM
printf '#!/bin/sh\nexit 0\n' >"$WORK/bin/ssh-keygen"
printf '#!/bin/sh\nexit 0\n' >"$WORK/bin/sleep"
chmod +x "$WORK/bin/"*

# step NAME: runs one step as Actions does. Its GITHUB_ENV carries over.
step() {
  NAME_OF_STEP="$1" yq -e '.jobs[].steps[] | select(.name == strenv(NAME_OF_STEP)) | .run' "$WORKFLOW" \
    | sed 's/-lt 275 /-lt 2 /' >"$WORK/step.sh"
  : >"$WORK/output"
  (
    set -a
    # shellcheck source=/dev/null
    . "$WORK/env"
    set +a
    cd "$WORK"
    PATH="$WORK/bin:$PATH" GITHUB_ENV="$WORK/env" GITHUB_OUTPUT="$WORK/output" \
      bash --noprofile --norc -eo pipefail "$WORK/step.sh"
  ) >"$WORK/out" 2>&1
}
says() { grep -qF -- "$1" "$WORK/out" || fail "no '$1' in the log"; }
output() { grep -qxF -- "$1" "$WORK/output"; }
condition() { NAME_OF_STEP="$1" yq -e '.jobs.ship.steps[] | select(.name == strenv(NAME_OF_STEP)) | .if' "$WORKFLOW"; }

SHA=1111111111111111111111111111111111111111
OTHER=2222222222222222222222222222222222222222
REVISION=org.opencontainers.image.revision
export APP=shop APP_DIR=app DEPLOY_SHA=$SHA ACTOR=tester GH_TOKEN=none ATTEST=true
export GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=Acme/shop GITHUB_REPOSITORY_OWNER=Acme
export SIGNER_REPO=kit/slipway SIGNER_PATH=.github/workflows/deploy.yml SIGNER_SHA=$OTHER
REGISTRY="$(yq -e '.jobs.ship.env.REGISTRY' "$DEPLOY")"
SBOM_TYPE="$(yq -e '.jobs.ship.env.SBOM_TYPE' "$DEPLOY")"
export REGISTRY SBOM_TYPE
: >"$WORK/env"

INPUTS="Check the inputs"
CHECK="Check the service and the image in config/deploy.yml"
TIP="Skip if production already runs a newer commit"
NAMES="Name the image and log in to the registry"
VERIFY="Verify the provenance of the existing image"
VERIFY_NEW="Verify the provenance of the exact digest"
SBOM="Look for a verified SBOM of the reused image"
SBOM_WRITE="Write the SBOM of the exact digest"
SBOM_VERIFY="Verify the SBOM of the exact digest"
KAMAL="Deploy the tested image"
LOOK="Look for an image of this commit in the registry"
REUSE="Reuse the verified image if Kamal will accept it"
BUILD="Build once, tagged by commit"
PUSH="Push the tested image"
SMOKE="Smoke-test the exact image"
LIVE="Prove the SHA is live on the public URL"

step "$INPUTS" || fail "refused good inputs"
APP=shop-application step "$INPUTS" || fail "refused an app that only starts like a reserved ending"
for ending in app owner backup; do
  if APP="shop-$ending" step "$INPUTS"; then fail "accepted the app shop-$ending"; fi
  says 'app must not end in -app, -owner or -backup'
done
for app in '' Shop 1shop shop_api 'shop;id' "$(printf 'shop\nx')"; do
  if APP="$app" step "$INPUTS"; then fail "accepted the app '$app'"; fi
  says 'app must be lowercase letters'
done
for sha in '' main refs/pull/1/head "${SHA%1}" "${SHA}1" "${SHA/1/A}" "$(printf '%s\nx' "$SHA")"; do
  if DEPLOY_SHA="$sha" step "$INPUTS"; then fail "accepted the sha '$sha'"; fi
  says 'sha must be a full 40-character commit SHA'
done
pass "Check the inputs refuses a bad app, a reserved ending and a bad sha"

# config TEXT: SVC, IMG and REG in it stand for the three good lines.
config() {
  local text="$1"
  text="${text//SVC/service: shop\\n}"
  text="${text//IMG/image: acme/shop\\n}"
  text="${text//REG/registry:\\n  server: ghcr.io\\n  username: a\\n}"
  printf '%b' "$text" >"$WORK/app/config/deploy.yml"
}
accepts_config() { config "$1"; step "$CHECK" || fail "refused $1"; }
refuses_config() { config "$1"; if step "$CHECK"; then fail "accepted $1"; fi; says "$2"; }
accepts_config 'SVCIMGREG'
accepts_config 'service: "shop" # why\r\nimage: '"'acme/shop'"'\r\nREG'
accepts_config '"service": &name shop\nIMGREGproxy: {host: *name}\n'
accepts_config '  service: shop\n  image: acme/shop\n  registry: {server: ghcr.io}\n'
accepts_config '<% hosts = %w[a b] %>\nSVCIMGREGservers:\n<% hosts.each do |h| %>\n  - <%= h %>\n<% end -%>\n'
accepts_config 'SVCIMGREG<% if ENV["X"] %>\nproxy: {host: a}\n<% else %>\nproxy: {host: b}\n<% end %>\n'
accepts_config 'x-web: &web {memory: 1g}\nSVCIMGREGservers:\n  web:\n    <<: *web\n    hosts: [a]\n'
cp "$ROOT/templates/service/config/deploy.yml" "$WORK/app/config/deploy.yml"
sed -i.bak -e 's/<app>/shop/g' -e 's/<owner>/acme/g' "$WORK/app/config/deploy.yml"
step "$CHECK" || fail "refused the filled-in service template"
pass "accepts every plain way to write a service and an image that match"

refuses_config 'service: other\nIMGREG' 'has service "other", but the app input is "shop"'
refuses_config 'IMGREGaccessories:\n  service: shop\n' 'exactly one service key at the top level. It has 0'
refuses_config 'service: <%= ENV["APP"] %>\nIMGREG' 'ERB on the service line'
refuses_config 'service: shop<% if true %>2<% end %>\nIMGREG' 'ERB on the service line'
refuses_config 'SVCimage: acme/<%= "shop" %>\nREG' 'ERB on the image line'
refuses_config 'SVCIMGregistry:\n  server: <%= "ghcr.io" %>\n' 'ERB on the server line under registry'
refuses_config 'SVCservice: other\nIMGREG' 'exactly one service key'
refuses_config 'SVC"service": other\nIMGREG' 'exactly one service key'
refuses_config 'SVC:service: other\nIMGREG' 'exactly one service key'
refuses_config 'SVCIMGimage: acme/old\nREG' 'exactly one image key'
refuses_config '<% if ENV["X"] %>\nSVC<% else %>\nservice: other\n<% end %>\nIMGREG' 'exactly one service key'
refuses_config 'x-base: &base {service: other}\nSVCIMGREG<<: *base\n' 'a merge, an alias or a tag as a key'
refuses_config 'x-base: &base {server: docker.io}\nSVCIMGregistry:\n  server: ghcr.io\n  <<: *base\n' 'a merge, an alias or a tag as a key'
refuses_config 'SVCIMGREGenv:\n  clear: {A: 1, A: 2}\n' 'the key "A" twice'
refuses_config 'SVCIMGREG---\nservice: other\n' 'exactly one YAML document'
refuses_config 'service: shop #\nservice: other\nIMGREG' 'exactly one service key'
refuses_config 'SVCimage: acme/shop-old\nREG' 'has image "acme/shop-old", but this workflow builds "acme/shop"'
refuses_config 'SVCimage: ghcr.io/acme/shop\nREG' 'has image "ghcr.io/acme/shop"'
refuses_config 'SVCIMGregistry:\n  username: a\n' 'exactly one server key under registry'
refuses_config 'SVCIMGregistry:\n  server: docker.io\n' 'has registry server "docker.io", but this workflow pushes to "ghcr.io"'
refuses_config 'SVCIMG' 'exactly one registry key'
refuses_config 'service: [shop\n' 'is not YAML'
refuses_config '' 'exactly one YAML document'
rm "$WORK/app/config/deploy.yml"
if step "$CHECK"; then fail "accepted a missing config"; fi
says 'does not exist'
pass "refuses a service, image or registry that differs, is missing, is ERB or can be replaced"

step "$NAMES" || fail "naming the image"
grep -qx "IMAGE=ghcr.io/acme/shop:$SHA" "$WORK/env" || fail "wrong image name"
: >"$WORK/env"
pass "the image name is the one that config/deploy.yml must have"

docker run -d --name "$NAME" -p 127.0.0.1::5000 "$REGISTRY_IMAGE" >/dev/null
HOST="$(docker port "$NAME" 5000/tcp | head -1)"
for _ in $(seq 1 50); do curl -fsS "http://$HOST/v2/" >/dev/null 2>&1 && break; sleep 0.2; done
export IMAGE_NAME="$HOST/acme/shop"
export IMAGE="$IMAGE_NAME:$SHA"
# The LABEL line tries to replace what the workflow sets.
printf 'FROM scratch\nARG GIT_SHA\nLABEL slipway.test=%s service=evil %s=evil\nCOPY Dockerfile /\n' "$NAME" "$REVISION" >"$WORK/app/Dockerfile"

# Copied from validate_image in lib/kamal/commands/builder/base.rb, Kamal 2.13.0.
kamal_validates() { docker inspect -f '{{ .Config.Labels.service }}' "$IMAGE" | grep -x shop >/dev/null; }

step "$LOOK" || fail "absent tag"
says 'HTTP 404'
says '::add-mask::test'
if output found=true; then fail "found an absent tag"; fi
pass "a missing tag leads to a build"

step "$BUILD" || fail "build"
kamal_validates || fail "Kamal would refuse the built image"
[ "$(docker inspect -f "{{ index .Config.Labels \"$REVISION\" }}" "$IMAGE")" = "$SHA" ] || fail "the Dockerfile replaced the revision label"
# Each label alone: the LABEL line of the Dockerfile wins for the one that is dropped.
for label in service "$REVISION"; do
  if DROP_LABEL="$label" step "$BUILD"; then fail "went on with a wrong label $label"; fi
  says 'does not carry the revision and service labels'
done
step "$BUILD" || fail "second build"
if FAKE_REMOTE="sha256:$(printf '%064d' 0)" step "$PUSH"; then fail "went on when the registry digest differs"; fi
says 'in the registry, not the pushed sha256:'
if grep -q '^IMAGE_DIGEST=' "$WORK/env"; then fail "kept a digest that the registry does not have"; fi
step "$PUSH" || fail "push"
pushed="$(grep '^IMAGE_DIGEST=' "$WORK/env" | tail -1)"
pass "the built image passes the Kamal check and is pushed"

: >"$WORK/env"
step "$LOOK" || fail "present tag"
output found=true || fail "missed a present tag"
grep -qxF "$pushed" "$WORK/env" || fail "wrong digest"
args_have() { local want; for want in "$@"; do grep -qxF -- "$want" "$WORK/gh-args" || fail "gh ran without $want: $(tr '\n' ' ' <"$WORK/gh-args")"; done; }
rm -f "$WORK/gh-args"
step "$VERIFY" || fail "verify"
args_have attestation verify "oci://$IMAGE_NAME@${pushed#*=}" --repo "$GITHUB_REPOSITORY" \
  --signer-workflow "$SIGNER_REPO/$SIGNER_PATH" --deny-self-hosted-runners
if FAKE_GH=1 step "$VERIFY"; then fail "went on after a refused provenance"; fi
says 'its provenance does not verify'
rm -f "$WORK/gh-args"
step "$VERIFY_NEW" || fail "verify the new digest"
args_have attestation verify "oci://$IMAGE_NAME@${pushed#*=}" --repo "$GITHUB_REPOSITORY" \
  --signer-workflow "$SIGNER_REPO/$SIGNER_PATH" --signer-digest "$SIGNER_SHA" --deny-self-hosted-runners
if FAKE_GH=1 step "$VERIFY_NEW"; then fail "went on after a refused provenance of the new digest"; fi
# actions/attest takes the predicate type from the version in the SBOM file.
[ "$SBOM_TYPE" = https://spdx.dev/Document/v2.3 ] || fail "the SBOM type is $SBOM_TYPE"
syft="$(NAME_OF_STEP="$SBOM_WRITE" yq -e '.jobs.ship.steps[] | select(.name == strenv(NAME_OF_STEP)) | .run' "$DEPLOY")"
[[ "$syft" == *'spdx-json@2.3='* ]] || fail "Syft writes another SPDX version than SBOM_TYPE"
for name in "$SBOM" "$SBOM_VERIFY"; do
  rm -f "$WORK/gh-args"
  step "$name" || fail "$name"
  args_have attestation verify "oci://$IMAGE_NAME@${pushed#*=}" --repo "$GITHUB_REPOSITORY" \
    --signer-workflow "$SIGNER_REPO/$SIGNER_PATH" --predicate-type "$SBOM_TYPE" --deny-self-hosted-runners
done
args_have --signer-digest "$SIGNER_SHA"
if NO_SBOM=1 step "$SBOM_VERIFY"; then fail "went on without the SBOM of the digest"; fi
pass "every verify step names the digest, the repo and the signer, and a refusal stops the run"

docker rmi -f "$IMAGE" >/dev/null
step "$REUSE" || fail "reuse"
output reuse=true || fail "did not reuse a good image"
kamal_validates || fail "Kamal would refuse the reused image"
pass "a present tag gives its digest and is reused"

ATTEST=false step "$LOOK" || fail "attest false"
if output found=true; then fail "attest false looked at the tag"; fi
says 'attest is false'
has_condition() { [ "$(condition "$1")" = "$2" ] || fail "the condition of '$1' is $(condition "$1")"; }
GO="steps.tip.outputs.skip != 'true'"
FRESH="$GO && steps.reuse.outputs.reuse != 'true'"
has_condition "$LOOK" "$GO"
has_condition "$VERIFY" "steps.image.outputs.found == 'true'"
has_condition "$REUSE" "steps.image.outputs.found == 'true'"
has_condition "$BUILD" "$FRESH"
has_condition "$SMOKE" "$GO"
has_condition "$PUSH" "$FRESH"
has_condition "Warn that provenance is off" "$GO && !inputs.attest"
for signs in "Attest build provenance" "$VERIFY_NEW"; do
  has_condition "$signs" "$FRESH && inputs.attest"
done
has_condition "$KAMAL" "$GO"
pass "attest: false never reuses an image"

# runs STEP REUSED SBOM-FOUND ATTEST: evaluates the condition of a step.
runs() {
  local text
  text="$(condition "$1")"
  text="${text//steps.tip.outputs.skip/\'\'}"
  text="${text//steps.reuse.outputs.reuse/\'$2\'}"
  text="${text//steps.sbom.outputs.found/\'$3\'}"
  text="${text//inputs.attest/\'$4\' == \'true\'}"
  [[ "$text" != *steps.* && "$text" != *inputs.* ]] || fail "cannot evaluate the condition of '$1': $text"
  eval "[[ $text ]]"
}
# A run that stopped between the two attestations left provenance and no SBOM.
SBOM_STEPS=("$SBOM_WRITE" "Attest the SBOM" "$SBOM_VERIFY")
runs "$SBOM" true '' true || fail "a reuse does not look for the SBOM"
NO_SBOM=1 step "$SBOM" || fail "stopped at a missing SBOM"
if output found=true; then fail "found an SBOM that is not there"; fi
for name in "${SBOM_STEPS[@]}"; do runs "$name" true '' true || fail "a reused image without an SBOM skips '$name'"; done
for name in "$BUILD" "$PUSH" "Attest build provenance"; do if runs "$name" true '' true; then fail "a missing SBOM starts '$name'"; fi; done
step "$SBOM" || fail "the SBOM of a reused image"
output found=true || fail "missed the SBOM"
for name in "${SBOM_STEPS[@]}"; do
  if runs "$name" true true true; then fail "'$name' runs again for an image with an SBOM"; fi
  runs "$name" '' '' true || fail "a new image skips '$name'"
  if runs "$name" '' '' false; then fail "'$name' runs with attest: false"; fi
done
order="$(yq '.jobs.ship.steps[].name' "$DEPLOY")"
[ "$(grep -nxF "$SBOM_VERIFY" <<<"$order" | cut -d: -f1)" -lt "$(grep -nxF "$KAMAL" <<<"$order" | cut -d: -f1)" ] || fail "the deploy comes before the SBOM check"
pass "a reused image without a verified SBOM gets one before the deploy, and one with it does not"

# plant LABEL...: puts an image with these labels under the tag. A flag wins over
# the LABEL line of the Dockerfile, and an empty service counts as none.
plant() {
  local flags=() label
  for label in "$@"; do flags+=(--label "$label"); done
  docker build -q "${flags[@]}" -t "$IMAGE" "$WORK/app" >/dev/null
  docker push -q "$IMAGE" >/dev/null
  step "$LOOK" || fail "lookup of an image with $*"
}
plant service= "$REVISION=$SHA"
step "$REUSE" || fail "stopped at an image without a service label"
if output reuse=true; then fail "reused an image without a service label"; fi
says 'Building it again'
if kamal_validates; then fail "the Kamal check accepts an image without a service label"; fi
step "$BUILD" || fail "rebuild"
kamal_validates || fail "Kamal would refuse the rebuild"
step "$PUSH" || fail "push of the rebuild"
pass "an image from before the service label is built again"

moved() { # moved REASON LABEL...
  local reason="$1"; shift
  plant "$@"
  if step "$REUSE"; then fail "went on with an image with $*"; fi
  says "$reason"
  says 'delete that tag in the registry and run again'
  if output reuse=true; then fail "reused an image with $*"; fi
}
moved "names an image of commit \"$OTHER\", not of $SHA" service=shop "$REVISION=$OTHER"
moved "names an image of commit \"$OTHER\"" service= "$REVISION=$OTHER"
moved 'names an image of commit' service=shop "$REVISION="
moved 'is an image of the service "other"' service=other "$REVISION=$SHA"
pass "a verified image of another commit or service stops the run"

stops() { if step "$LOOK"; then fail "went on after $1"; fi; says "$2"; if output found=true; then fail "found after $1"; fi; }
for status in 301 401 403 429 500 503; do FAKE_STATUS=$status stops "HTTP $status" "HTTP $status"; done
FAKE_STATUS=200 stops "a missing digest" 'gave no digest'
FAKE_TOKEN=refused stops "a refused token" 'gave no token'
docker stop -t 1 "$NAME" >/dev/null
stops "a dead registry" 'did not answer'
pass "any other registry answer stops the run"

# /cut promises more bytes than it sends, so curl fails after a 200.
cat >"$WORK/server.py" <<'PY'
import http.server, sys
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        cut, path = self.path.startswith("/cut"), self.path.removeprefix("/cut")
        cut_version = self.path.startswith("/badversion")
        path = path.removeprefix("/badversion")
        body = b'{"sha":"%s"}' % sys.argv[1].encode()
        moved = path in ("/moved/up", "/movedversion/version.json")
        path = path.removeprefix("/movedversion").removeprefix("/moved")
        self.send_response(503 if path.startswith("/down") else 302 if moved else 200)
        short = (cut and path == "/up") or (cut_version and path == "/version.json")
        self.send_header("Content-Length", str(len(body) + (50 if short else 0)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *args): pass
# The single-threaded server refused a connection when the cases came fast.
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_port, flush=True)
server.serve_forever()
PY
python3 -I "$WORK/server.py" "$SHA" >"$WORK/port" &
SERVER=$!
for _ in $(seq 1 50); do [ ! -s "$WORK/port" ] || break; sleep 0.1; done
PORT="$(cat "$WORK/port")"
export APP_URL="http://127.0.0.1:$PORT" APP_PORT="$PORT" TARGET=$SHA
rollback_live() { WORKFLOW="$ROLLBACK" step "$LIVE"; }
step "$LIVE" || fail "live check"
rollback_live || fail "live check of the rollback"
step "$SMOKE" || fail "smoke test"
if FAKE_RM=1 step "$SMOKE"; then fail "went on with the smoke container still there"; fi
says 'its container cannot be removed'
for bad in cut badversion moved movedversion; do
  if APP_URL="$APP_URL/$bad" step "$LIVE"; then fail "live check accepted $bad"; fi
  says 'never served'
  if APP_URL="$APP_URL/$bad" rollback_live; then fail "live check of the rollback accepted $bad"; fi
  says 'never served'
  # The step only appends a path, so the port can carry the prefix.
  if APP_PORT="$PORT/$bad" step "$SMOKE"; then fail "smoke test accepted $bad"; fi
  says 'never turned ready'
done
pass "the live checks and the smoke test need a complete 200 on /up and /version.json"

FIRST_DEPLOY=false step "$TIP" || fail "read of the live version"
for bad in badversion movedversion; do
  if APP_URL="$APP_URL/$bad" FIRST_DEPLOY=false step "$TIP"; then fail "read a live version from $bad"; fi
  says 'Cannot read'
done
says 'HTTP 302'
APP_URL="$APP_URL/movedversion" FIRST_DEPLOY=true step "$TIP" || fail "a first deploy needs no live version"
# docs/restore.md deploys behind the maintenance page, which answers 503.
if APP_URL="$APP_URL/down" FIRST_DEPLOY=false step "$TIP"; then fail "read a live version from a maintenance page"; fi
says 'HTTP 503'
APP_URL="$APP_URL/down" FIRST_DEPLOY=true step "$TIP" || fail "first_deploy does not get past a maintenance page"
if output skip=true; then fail "a deploy behind a maintenance page was skipped"; fi
pass "the read of the live version needs a complete 200"

# kamal_says SERVICE IMAGE
kamal_says() {
  cat >"$WORK/kamal.yml" <<YML
---
:roles:
- web
:version: '$SHA'
:absolute_image: $2
:service_with_version: $1-$SHA
:ssh_options:
  :user: deploy
:accessories:
  backup:
    host: prod-1
    env:
      clear:
        SINCE: 2026-12-01
YML
}
IMAGE_DIGEST="sha256:$(printf '%064d' 1)"
export IMAGE_DIGEST FAKE_REMOTE="$IMAGE_DIGEST"
: >"$WORK/env"
kamal_says shop "$IMAGE"
step "$KAMAL" || fail "deploy"
grep -qx "exec kamal deploy --skip-push --version=$SHA" "$WORK/deployed" || fail "Kamal did not deploy"
stops_kamal() { # stops_kamal REASON
  rm -f "$WORK/deployed"
  if step "$KAMAL"; then fail "deployed although $1"; fi
  says "$2"
  [ ! -e "$WORK/deployed" ] || fail "called kamal deploy although $1"
}
kamal_says shop "$HOST/acme/shop-old:$SHA"
stops_kamal "Kamal has another image" "Kamal would deploy shop-$SHA from $HOST/acme/shop-old:$SHA, but"
kamal_says other "$IMAGE"
stops_kamal "Kamal has another service" "Kamal would deploy other-$SHA from"
echo 'not: [yaml' >"$WORK/kamal.yml"
stops_kamal "kamal config is unreadable" 'Psych::SyntaxError'
kamal_says shop "$IMAGE"
FAKE_REMOTE="sha256:$(printf '%064d' 2)" stops_kamal "the tag moved" 'not the tested'
pass "Kamal deploys only the service, the image and the digest that this run tested"

# Each form below passes `kamal config` of Kamal 2.13.0, which prints it back as it is.
accessory() { kamal_says shop "$IMAGE"; printf '  db:\n    host: prod-1\n    %b\n' "$1" >>"$WORK/kamal.yml"; }
keeps_port() { accessory "$1"; step "$KAMAL" || fail "refused an accessory with $1"; }
refuses_port() { # refuses_port ACCESSORY-LINES [FIELD]
  accessory "$1"
  stops_kamal "an accessory has $1" "The accessory db publishes a port outside loopback, or in a form that this step does not accept, with ${2:-port}."
  says 'Bind it to loopback'
}
refuses_network() { # refuses_network ACCESSORY-LINES [FIELD]
  accessory "$1"
  stops_kamal "an accessory has $1" "The accessory db uses the host network, or a network without a plain name, with ${2:-network}."
}
refuses_option() { # refuses_option ACCESSORY-LINES NAME
  accessory "$1"
  stops_kamal "an accessory has $1" "The accessory db has the option \"$2\" with a name or a value"
  if grep -qE '0\.0\.0\.0|-P|hunter2' "$WORK/out"; then fail "the log shows more than the name of the option"; fi
}
keeps_port 'port: 127.0.0.1:5432:5432'
keeps_port 'port: "127.0.0.1:53:53/udp"'
keeps_port 'port: 127.0.0.1::5432'
keeps_port 'port: 127.0.0.1:8000-8010:8000-8010'
keeps_port 'port: "[::1]:5432:5432"'
keeps_port 'port: ""'
keeps_port 'port: "  "'
keeps_port 'options:\n      publish: []'
keeps_port 'options:\n      memory: 1g'
keeps_port 'options:\n      publish: 127.0.0.1:5432:5432'
keeps_port 'options:\n      publish: ["127.0.0.1:81:81", "[::1]:81:81"]'
keeps_port 'port: "[0:0:0:0:0:0:0:1]::8080"'
keeps_port 'port: 127.0.0.2:5432:5432'
keeps_port 'port: 127.0.0.1:5432:5432/TCP'
keeps_port 'port: "127.0.0.1:53:53/Udp"'
keeps_port 'port: "[::1]:53:53/SCTP"'
refuses_port 'port: 0.0.0.0:5432:5432'
refuses_port 'port: "[::]:5432:5432"'
refuses_port 'port: "[::ffff:0.0.0.0]:5432:5432"'
refuses_port 'port: 10.0.0.5:5432:5432'
# Docker takes the first two for loopback. The step cannot be sure that every tool does.
refuses_port 'port: "[::ffff:127.0.0.1]:5432:5432"'
refuses_port 'port: "[::ffff:7f00:1]:5432:5432"'
refuses_port 'port: "[::1%lo]:5432:5432"'
refuses_port 'port: "[::2]:5432:5432"'
refuses_port 'port: "[1::1::1]:5432:5432"'
refuses_port 'port: 128.0.0.1:5432:5432'
refuses_port 'port: 127.0.0.010:5432:5432'
refuses_port 'port: 127.0.0.1/0:5432:5432'
refuses_port 'port: 127.0.0.1:5432:5432/tcp -P'
refuses_port 'port: 127.0.0.1:5432:5432/icmp'
refuses_port 'port: 127.0.0.1:81:81 --publish 0.0.0.0:80:80'
refuses_port 'port: "127.0.0.1:81:81\\n0.0.0.0:80:80"'
refuses_port 'options:\n      publish: 0.0.0.0:81:81' options.publish
refuses_port 'options:\n      publish: ["127.0.0.1:81:81", "0.0.0.0:82:82"]' options.publish
refuses_port 'options:\n      :publish: 81:81' options.publish
refuses_port 'options:\n      publish-all: true' options.publish-all
# Kamal leaves out the value of an empty option, and Docker takes the next word for it.
refuses_port 'options:\n      publish: ""' options.publish
refuses_port 'options:\n      publish:' options.publish
refuses_port 'options:\n      publish: "   "' options.publish
refuses_port 'options:\n      publish: true' options.publish
refuses_port 'options:\n      publish: ["127.0.0.1:80:80", ""]' options.publish
# Kamal 2.13.0 refuses these itself. The step must not depend on that.
refuses_port 'port: 5432'
refuses_port 'port: 5432:5432'
# Every bad port shows, not only the first one.
accessory 'port: 0.0.0.0:1:1\n  cache:\n    port: 0.0.0.0:2:2'
stops_kamal "two accessories have a public port" 'The accessory db publishes a port'
says 'The accessory cache publishes a port'
pass "an accessory port that is not on loopback stops the deploy"

keeps_port 'network: kamal'
keeps_port 'network: shop_net.1'
keeps_port 'options:\n      network: shop-net\n      network-alias: db'
refuses_network 'network: host'
refuses_network 'network: kamal -p 0.0.0.0:81:81'
refuses_network 'network: "container:web"'
refuses_network 'network: ""'
refuses_network 'options:\n      network: host' options.network
refuses_network 'options:\n      net: host' options.net
refuses_network 'options:\n      :network: [shop-net, host]' options.network
refuses_network 'options:\n      network: name=host' options.network
# shellcheck disable=SC2016 # The shell of the server would fill this in.
refuses_network 'options:\n      network: "${X:-host}"' options.network
refuses_network 'options:\n      network: true' options.network
pass "an accessory on the host network, or on one with an unclear name, stops the deploy"

keeps_port 'options:\n      memory: 1g\n      memory-swap: -1\n      init: true\n      cap-add: [CHOWN, SETUID]\n      health-cmd: pg_isready -U postgres'
refuses_option 'options:\n      memory=128m -p 0.0.0.0:5432:5432: true' memory
refuses_option 'options:\n      memory=128m -P: true' memory
refuses_option 'options:\n      :memory=128m -P: true' memory
refuses_option 'options:\n      "init\\n-P": true' init
refuses_option 'options:\n      env=PASSWORD=hunter2: true' env
refuses_option 'options:\n      env=PASSWORD=hunter2 publish: true' env
refuses_option 'options:\n      publish=0.0.0.0:81:81: true' publish
# Kamal quotes these values. Docker 29 still opens the port, because --label takes --memory.
refuses_option 'options:\n      label: true\n      memory: "-P"' memory
refuses_option 'options:\n      label: true\n      memory: ["--publish=0.0.0.0:81:81"]' memory
# shellcheck disable=SC2016 # The shell of the server would fill this in.
refuses_option 'options:\n      label: true\n      memory: "${X:--P}"' memory
pass "an accessory option that can carry a second Docker flag stops the deploy"

# Kamal 2.13.0 puts each of these in docker run without quotes.
refuses() { accessory "$1"; stops_kamal "an accessory has $1" "The accessory db has $2"; }
keeps_port 'service: Shop_db.1'
keeps_port 'service: 1'
refuses 'service: db -p 0.0.0.0:81:81' 'a service that is not a plain container name'
refuses 'service: ""' 'a service that is not a plain container name'
refuses 'service: "db\\n-P"' 'a service that is not a plain container name'
accessory 'port: ""\n  "db2 -p 0.0.0.0:81:81":\n    service: db2'
stops_kamal "the key of an accessory holds a flag" 'The accessory db2 has a key that is not a plain container name'
# shellcheck disable=SC2016 # The shell of the server would fill these in.
keeps_port 'volumes: ["/:/hostfs:ro", "data:/data:ro,z", "$HOME/a:/a", "${PWD}/b:/b", "$(pwd)/c:/c", "~/d:/d"]'
keeps_port 'files:\n      - my file.conf:/etc/a.conf:ro\n      - local: my file.erb\n        remote: /etc/b.conf\n        mode: "0644"'
keeps_port 'directories:\n      - data:/data\n      - local: /srv/data\n        remote: /srv\n        options: z'
keeps_port 'labels:\n      traefik.http.routers.db.tls.domains[0].main: "a b"\n      com.example/team: x'
keeps_port 'env:\n      clear:\n        discovery.type: single node -P\n      secret: [A, "B:C"]'
keeps_port 'env:\n      PLAIN: a b'
# shellcheck disable=SC2016 # The shell of the server would fill these in.
for bad in 'a:/b -p 0.0.0.0:81:81' '' '-P' 'a:/b;id' 'a:/b\\n-P' '$(id):/b' '${IFS}-P' '{a:/b,-P}' '`id`:/b'; do
  refuses "volumes: [\"a:/b\", \"$bad\"]" 'an entry in volumes'
done
refuses 'files: ["a:/b:ro -P"]' 'an entry in files'
refuses 'files: [{local: a, remote: /b -P}]' 'an entry in files'
refuses 'files: [{local: a, remote: /b, options: ro -P}]' 'an entry in files'
refuses 'directories: ["a -P:/b"]' 'an entry in directories'
refuses 'directories: [{local: a -P, remote: /b}]' 'an entry in directories'
refuses 'labels: {"a=b -P": c}' 'an entry in labels'
refuses 'env: {clear: {"A=b -P": c}}' 'an entry in env.clear'
refuses 'env: {"A=b -P": c}' 'an entry in env.clear'
pass "a name, path or volume that can carry a second Docker flag stops the deploy"

for template in platform service infisical; do
  kamal_says shop "$IMAGE"
  yq '.accessories' "$ROOT/templates/$template/config/deploy.yml" >"$WORK/accessories"
  yq -i '.":accessories" = load("'"$WORK/accessories"'")' "$WORK/kamal.yml"
  step "$KAMAL" || fail "refused the accessories of templates/$template"
done
pass "the accessories of every template pass"

# The log of a public repo is public, and any of these can hold a password.
for bad in 'port: MARKER' 'port: 0.0.0.0:81:81 MARKER' 'network: "kamal MARKER"' 'service: "db MARKER"' \
  'options: {publish: "0.0.0.0:81:81 MARKER"}' 'options: {network: "host MARKER"}' 'options: {memory: "-MARKER"}' \
  'options: {"env=MARKER": true}' 'options: {"env=PASSWORD=MARKER publish": true}' 'options: {"publish=MARKER": true}' \
  'volumes: ["a MARKER"]' 'files: ["a:b MARKER"]' 'directories: ["a MARKER"]' 'labels: {"a MARKER": b}' \
  'env: {clear: {"A=MARKER -P": b}}' 'port: ""\n  "x MARKER": {}'; do
  accessory "$bad"
  stops_kamal "an accessory has $bad" '::error::The accessory '
  if grep -qF MARKER "$WORK/out"; then fail "the log shows the value of $bad"; fi
done
pass "a refusal prints no value and no malformed key"

kamal_says shop "$IMAGE"
sed 's/^migrate_command=.*/migrate_command="migrate up"/' "$HOOK" >"$WORK/hook"
hook() { (cd "$WORK" && HOME="$WORK/home" PATH="$WORK/bin:$PATH" KAMAL_VERSION="$SHA" MIGRATE_DATABASE_URL=x bash "$WORK/hook") >"$WORK/out" 2>&1; }
mkdir -p "$WORK/home"
# The raw file names another image, so a hook that reads it goes wrong here.
config 'SVCimage: acme/shop-old\nREG'
hook || fail "the pre-deploy hook"
grep -qF -- "-e DATABASE_URL $IMAGE migrate up" "$WORK/docker-run" || fail "the hook ran $(cat "$WORK/docker-run")"
[ "$(cat "$WORK/docker-host")" = ssh://deploy@prod-1 ] || fail "the hook migrated on $(cat "$WORK/docker-host")"
grep -qxF -- "--version=$SHA" "$WORK/kamal-args" || fail "the hook asked Kamal for another version"
if grep -q -- --destination "$WORK/kamal-args"; then fail "the hook named a destination that Kamal has not"; fi
KAMAL_DESTINATION=prod-2 hook || fail "the hook with a destination"
grep -qxF -- "--destination=prod-2" "$WORK/kamal-args" || fail "the hook dropped the destination"
: >"$WORK/kamal.yml"
if hook; then fail "the hook went on without an answer from Kamal"; fi
says 'cannot read the image'
pass "the pre-deploy hook migrates with the image that Kamal deploys"
