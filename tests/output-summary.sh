#!/usr/bin/env bash
# Tests scripts/output-summary.sh against small `tofu output -json` documents,
# and runs the step of .github/workflows/infra.yml that calls it, taken from the
# file itself, with a fake tofu. Needs jq and yq 4.
# shellcheck disable=SC2016 # The dollar signs belong to jq, the backticks to Markdown.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/output-summary.sh"
WORKFLOW="$ROOT/.github/workflows/infra.yml"
STEP="Write the values for the app repos to the job summary"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

SECRET=do-not-print-me
fail() { echo "FAIL: $*" >&2; [ ! -f "$WORK/out" ] || cat "$WORK/out" >&2; exit 1; }
pass() { echo "ok - $*"; }

# outputs CHANGE: the outputs of two apps, one with its CI turned off, after the
# jq expression CHANGE.
outputs() {
  jq -n --arg s "$SECRET" '
    def out: {sensitive: false, type: ["map", "string"], value: .};
    {ts_client_ids: ({shop: "Tshop-CNTRL"} | out), ts_audiences: ({shop: "api.tailscale.com/Tshop-CNTRL"} | out),
     backup_buckets: ({blog: "acme-blog", shop: "acme-shop"} | out), servers: ({"prod-1": {ipv4: $s}} | out),
     registry_tokens: ({shop: $s} | out)}
    | '"$1" >"$WORK/outputs"
}
# summary: every run also checks that the marker reaches neither stream.
summary() {
  bash "$SCRIPT" <"$WORK/outputs" >"$WORK/out" 2>"$WORK/err" || fail "$NAME: the script failed. $(cat "$WORK/err")"
  if grep -q "$SECRET" "$WORK/out" "$WORK/err"; then fail "$NAME: printed the marker"; fi
}
# json: the one fenced block of the summary, read as a script would read it.
json() {
  [ "$(grep -c '^```json$' "$WORK/out")" = 1 ] || fail "$NAME: not exactly one JSON block"
  sed -n '/^```json$/,/^```$/{/^```/!p;}' "$WORK/out" | jq -cS .
}
expect_json() { [ "$(json)" = "$(jq -cnS "$1")" ] || fail "$NAME: wrong JSON: $(json)"; }
has() { grep -qF -- "$1" "$WORK/out" || fail "$NAME: no line with: $1"; }

NAME="the three maps, and no other output"
outputs .
summary
expect_json '{ts_client_ids: {shop: "Tshop-CNTRL"}, ts_audiences: {shop: "api.tailscale.com/Tshop-CNTRL"}, backup_buckets: {blog: "acme-blog", shop: "acme-shop"}}'
has '| App | `TS_CLIENT_ID` | `TS_AUDIENCE` | `R2_BUCKET` |'
has '| `shop` | `Tshop-CNTRL` | `api.tailscale.com/Tshop-CNTRL` | `acme-shop` |'
has '| `blog` | - | - | `acme-blog` |'
if grep -qE 'servers|prod-1|registry_tokens|Not shown' "$WORK/out"; then fail "$NAME: names more than the three"; fi
pass "prints $NAME"

NAME="a sensitive output"
outputs '.ts_audiences |= (.sensitive = true | .value.shop = $s)'
summary
expect_json '{ts_client_ids: {shop: "Tshop-CNTRL"}, backup_buckets: {blog: "acme-blog", shop: "acme-shop"}}'
has 'Not shown: the output `ts_audiences` is marked sensitive.'
pass "leaves out $NAME"

NAME="an output that does not say whether it is sensitive"
outputs '.ts_audiences |= (del(.sensitive) | .value.shop = $s)'
summary
has 'Not shown: the output `ts_audiences` is marked sensitive.'
pass "leaves out $NAME"

NAME="a missing output"
outputs 'del(.backup_buckets)'
summary
expect_json '{ts_client_ids: {shop: "Tshop-CNTRL"}, ts_audiences: {shop: "api.tailscale.com/Tshop-CNTRL"}}'
has 'Not shown: the output `backup_buckets` is missing.'
pass "passes with $NAME"

NAME="no outputs at all"
echo '{}' >"$WORK/outputs"
summary
expect_json '{}'
[ "$(grep -c 'is missing' "$WORK/out")" = 3 ] || fail "$NAME: not three notes"
pass "passes with $NAME"

NAME="an empty app list"
outputs '.ts_client_ids.value = {} | .ts_audiences.value = {} | .backup_buckets.value = {}'
summary
expect_json '{ts_client_ids: {}, ts_audiences: {}, backup_buckets: {}}'
has 'These outputs name no app.'
if grep -qE '^\||Not shown' "$WORK/out"; then fail "$NAME: has a table or a note"; fi
pass "passes with $NAME"

NAME="a value of another form"
for value in '$s' '[$s]' 'null' '{shop: {id: $s}}' '{shop: null}' '{shop: "a\n```\n\($s)"}' '{shop: "a | \($s)"}' '{"a`\($s)": "b"}' '{shop: "a\u0000\($s)"}' '{shop: "a\u001b\($s)"}'; do
  outputs ".ts_client_ids.value = $value"
  summary
  has 'Not shown: the output `ts_client_ids` does not map app names to plain text.'
  has '| `shop` | `api.tailscale.com/Tshop-CNTRL` | `acme-shop` |'
done
pass "leaves out $NAME"

NAME="input that is not the JSON of tofu output"
for input in '' "$SECRET" "[\"$SECRET\"]" "{\"a\": \"$SECRET\"" "{} {\"a\": \"$SECRET\"}"; do
  printf '%s' "$input" >"$WORK/outputs"
  if bash "$SCRIPT" <"$WORK/outputs" >"$WORK/out" 2>"$WORK/err"; then fail "$NAME: passed: $input"; fi
  [ ! -s "$WORK/out" ] || fail "$NAME: printed something"
  # An error of jq can quote the input, so only the message of the script may show.
  [ "$(cat "$WORK/err")" = "The input is not the JSON of tofu output." ] || fail "$NAME: another error: $(cat "$WORK/err")"
done
pass "refuses $NAME"

# The step itself, with the shell options that GitHub gives to `shell: bash`.
mkdir "$WORK/bin"
cat >"$WORK/bin/tofu" <<SH
#!/bin/sh
[ "\$*" = "output -json" ] || { echo "unexpected: tofu \$*" >&2; exit 2; }
[ -z "\${FAKE_FAIL:-}" ] || { echo "Error: no state" >&2; exit 1; }
cat "$WORK/outputs"
SH
chmod 0755 "$WORK/bin/tofu"
NAME_OF_STEP="$STEP" yq -e '.jobs.apply.steps[] | select(.name == strenv(NAME_OF_STEP)) | .run' "$WORKFLOW" >"$WORK/step"
step() {
  : >"$WORK/out"
  env "$@" PATH="$WORK/bin:$PATH" SUMMARY="$SCRIPT" GITHUB_STEP_SUMMARY="$WORK/out" \
    bash --noprofile --norc -eo pipefail "$WORK/step" >"$WORK/log" 2>&1 || fail "$NAME: the step failed. $(cat "$WORK/log")"
  if grep -q "$SECRET" "$WORK/out" "$WORK/log"; then fail "$NAME: printed the marker"; fi
}

NAME="the workflow step"
outputs .
step
has '| `shop` | `Tshop-CNTRL` | `api.tailscale.com/Tshop-CNTRL` | `acme-shop` |'
[ ! -s "$WORK/log" ] || fail "$NAME: wrote to the log: $(cat "$WORK/log")"
pass "$NAME writes the summary"

NAME="the workflow step without readable outputs"
step FAKE_FAIL=1
grep -q '^::warning::' "$WORK/log" || fail "$NAME: no warning"
pass "$NAME warns and does not fail a good apply"

NAME="the place of the step"
[ "$(yq '[.jobs[].steps[] | select(.run == "*tofu output*")] | length' "$WORKFLOW")" = 1 ] || fail "$NAME: not exactly one step reads the outputs"
[ "$(yq '.jobs.apply.steps[-3:] | .[].name' "$WORKFLOW")" = "Apply the reviewed code
$STEP
Remove the secrets from the job env" ] || fail "$NAME: not between the apply and the removal of the secrets"
# Any condition could make it run after a failed apply.
[ "$(NAME_OF_STEP="$STEP" yq '.jobs.apply.steps[] | select(.name == strenv(NAME_OF_STEP)) | has("if")' "$WORKFLOW")" = false ] || fail "$NAME: it has a condition"
pass "$NAME is after a successful apply only"
