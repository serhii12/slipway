#!/usr/bin/env bash
# Runs the image steps of .github/workflows/deploy.yml, taken from the file
# itself, against a local registry. Needs Docker, yq 4, jq, curl and python3.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORKFLOW="$ROOT/.github/workflows/deploy.yml"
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
REAL_CURL="$(command -v curl)" REAL_DOCKER="$(command -v docker)"
export REAL_CURL REAL_DOCKER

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
cat >"$WORK/bin/docker" <<'SHIM'
#!/usr/bin/env bash
case "$1" in run | rm | logs) exit 0 ;; esac
exec "$REAL_DOCKER" "$@"
SHIM
printf '#!/bin/sh\nexit 0\n' >"$WORK/bin/sleep"
chmod +x "$WORK/bin/"*

# step NAME: runs one step as Actions does. Its GITHUB_ENV carries over.
step() {
  NAME_OF_STEP="$1" yq -e '.jobs.ship.steps[] | select(.name == strenv(NAME_OF_STEP)) | .run' "$WORKFLOW" \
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
export APP=shop APP_DIR=app DEPLOY_SHA=$SHA ACTOR=tester GH_TOKEN=none ATTEST=true
export GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=acme/shop
: >"$WORK/env"

CHECK="Check that app is the Kamal service name"
LOOK="Look for an image of this commit in the registry"
REUSE="Reuse the verified image if Kamal will accept it"
BUILD="Build once, tagged by commit"
PUSH="Push the tested image"
SMOKE="Smoke-test the exact image"
LIVE="Prove the SHA is live on the public URL"

config() { printf '%b' "$1" >"$WORK/app/config/deploy.yml"; }
for good in 'service: shop\n' 'service: "shop" # why\nimage: a/shop\n' "<% x = 1 %>\nservice: 'shop'\r\n"; do
  config "$good"
  step "$CHECK" || fail "refused $good"
  grep -qx 'SERVICE=shop' "$WORK/env" || fail "no SERVICE for $good"
done
pass "accepts a service that equals app"
refuses_config() { config "$1"; if step "$CHECK"; then fail "accepted $1"; fi; says "$2"; }
refuses_config 'service: other\n' 'app input is shop, but service in app/config/deploy.yml is other'
refuses_config 'image: a/shop\naccessories:\n  service: shop\n' 'exactly one top-level service line'
refuses_config 'service: <%= ENV["APP"] %>\n' 'exactly one top-level service line'
refuses_config 'service: shop\nservice: other\n' 'exactly one top-level service line'
rm "$WORK/app/config/deploy.yml"
if step "$CHECK"; then fail "accepted a missing config"; fi
says 'does not exist'
pass "refuses a service that differs, is missing, is ERB or is there twice"

docker run -d --name "$NAME" -p 127.0.0.1::5000 "$REGISTRY_IMAGE" >/dev/null
HOST="$(docker port "$NAME" 5000/tcp | head -1)"
for _ in $(seq 1 50); do curl -fsS "http://$HOST/v2/" >/dev/null 2>&1 && break; sleep 0.2; done
export IMAGE_NAME="$HOST/acme/shop"
export IMAGE="$IMAGE_NAME:$SHA"
printf 'FROM scratch\nARG GIT_SHA\nLABEL slipway.test=%s\nCOPY Dockerfile /\n' "$NAME" >"$WORK/app/Dockerfile"

# Copied from validate_image in lib/kamal/commands/builder/base.rb, Kamal 2.13.0.
kamal_validates() { docker inspect -f '{{ .Config.Labels.service }}' "$IMAGE" | grep -x shop >/dev/null; }

step "$LOOK" || fail "absent tag"
says 'HTTP 404'
if output found=true; then fail "found an absent tag"; fi
pass "a missing tag leads to a build"

step "$BUILD" || fail "build"
kamal_validates || fail "Kamal would refuse the built image"
step "$PUSH" || fail "push"
pushed="$(grep '^IMAGE_DIGEST=' "$WORK/env" | tail -1)"
pass "the built image passes the Kamal check and is pushed"

: >"$WORK/env"; echo SERVICE=shop >"$WORK/env"
step "$LOOK" || fail "present tag"
output found=true || fail "missed a present tag"
grep -qxF "$pushed" "$WORK/env" || fail "wrong digest"
docker rmi -f "$IMAGE" >/dev/null
step "$REUSE" || fail "reuse"
output reuse=true || fail "did not reuse a good image"
kamal_validates || fail "Kamal would refuse the reused image"
pass "a present tag gives its digest and is reused"

ATTEST=false step "$LOOK" || fail "attest false"
if output found=true; then fail "attest false looked at the tag"; fi
says 'attest is false'
[ "$(condition "Verify the provenance of the existing image")" = "steps.image.outputs.found == 'true'" ] || fail "verify condition"
[ "$(condition "$REUSE")" = "steps.image.outputs.found == 'true'" ] || fail "reuse condition"
[ "$(condition "$BUILD")" = "steps.tip.outputs.skip != 'true' && steps.reuse.outputs.reuse != 'true'" ] || fail "build condition"
pass "attest: false never reuses an image"

for label in "" "--label service=other"; do
  # shellcheck disable=SC2086 # An empty label must vanish.
  docker build -q $label -t "$IMAGE" "$WORK/app" >/dev/null
  docker push -q "$IMAGE" >/dev/null
  step "$LOOK" || fail "lookup with '$label'"
  step "$REUSE" || fail "label check with '$label'"
  if output reuse=true; then fail "reused an image with '$label'"; fi
  says 'Building it again'
  if kamal_validates; then fail "the Kamal check accepts '$label'"; fi
  step "$BUILD" || fail "rebuild after '$label'"
  kamal_validates || fail "Kamal would refuse the rebuild after '$label'"
  step "$PUSH" || fail "push after '$label'"
done
pass "a missing or wrong service label leads to a new build"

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
        self.send_response(200)
        short = (cut and path == "/up") or (cut_version and path == "/version.json")
        self.send_header("Content-Length", str(len(body) + (50 if short else 0)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *args): pass
server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
print(server.server_port, flush=True)
server.serve_forever()
PY
python3 -I "$WORK/server.py" "$SHA" >"$WORK/port" &
SERVER=$!
for _ in $(seq 1 50); do [ ! -s "$WORK/port" ] || break; sleep 0.1; done
PORT="$(cat "$WORK/port")"
APP_URL="http://127.0.0.1:$PORT" step "$LIVE" || fail "live check"
APP_PORT="$PORT" step "$SMOKE" || fail "smoke test"
for bad in cut badversion; do
  if APP_URL="http://127.0.0.1:$PORT/$bad" step "$LIVE"; then fail "live check accepted $bad"; fi
  says 'never served'
  # The step only appends a path, so the port can carry the prefix.
  if APP_PORT="$PORT/$bad" step "$SMOKE"; then fail "smoke test accepted $bad"; fi
  says 'never turned ready'
done
pass "the live check and the smoke test refuse a transfer that fails after a 200"
