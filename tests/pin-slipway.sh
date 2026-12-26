#!/usr/bin/env bash
# Tests scripts/pin-slipway.sh against a local git repo, with no network.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PIN="$ROOT/scripts/pin-slipway.sh"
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
first="$(g rev-parse HEAD)"
tag_object="$(g rev-parse v1.0.0)"
g commit -q --allow-empty -m two
second="$(g rev-parse HEAD)"
g checkout -q -b unmerged
g commit -q --allow-empty -m three
unmerged="$(g rev-parse HEAD)"
g checkout -q main
URL="file://$WORK/upstream"

make_caller() {
  rm -rf "$WORK/caller"
  mkdir -p "$WORK/caller/.github/workflows" "$WORK/caller/config" "$WORK/caller/infra"
  cat >"$WORK/caller/.github/workflows/deploy.yml" <<'YAML'
jobs:
  deploy:
    uses: acme/slipway/.github/workflows/deploy.yml@<full-sha>
  other:
    uses: someone/else/.github/workflows/deploy.yml@<full-sha>
  steps:
    - uses: actions/checkout@<full-sha>
YAML
  printf '    image: ghcr.io/acme/slipway-backup:<sha>\n' >"$WORK/caller/config/deploy.yml"
  printf 'module "x" {\n  source = "git::https://github.com/acme/slipway.git//infra/modules/x?ref=<full-sha>"\n}\n' \
    >"$WORK/caller/infra/main.tf"
}

snapshot() { (cd "$WORK/caller" && find . -type f -exec cksum {} + | sort); }

# --- A dry run prints the change and writes nothing.
make_caller
before="$(snapshot)"
out="$("$PIN" --url "$URL" --no-image-check v1.0.0 "$WORK/caller")"
[ "$(snapshot)" = "$before" ] || fail "dry run changed files"
grep -q "^+    uses: acme/slipway/.github/workflows/deploy.yml@$first # v1.0.0" <<<"$out" \
  || fail "dry run did not show the new pin"
pass "dry run shows the diff and changes nothing"

# --- An annotated tag pins the commit, never the tag object.
"$PIN" --write --url "$URL" --no-image-check v1.0.0 "$WORK/caller" >/dev/null
grep -q "deploy.yml@$first # v1.0.0\$" "$WORK/caller/.github/workflows/deploy.yml" \
  || fail "uses line not pinned to the tag's commit"
grep -rq "$tag_object" "$WORK/caller" && fail "pinned the tag object instead of the commit"
grep -q "slipway-backup:$first\$" "$WORK/caller/config/deploy.yml" || fail "backup image not pinned"
grep -q "?ref=$first\"" "$WORK/caller/infra/main.tf" || fail "module source not pinned"
pass "tag resolves to its commit in workflows, Kamal and OpenTofu files"

# --- Other repos and actions keep their refs.
grep -q 'someone/else/.github/workflows/deploy.yml@<full-sha>' "$WORK/caller/.github/workflows/deploy.yml" \
  || fail "rewrote another repo's workflow ref"
grep -q 'actions/checkout@<full-sha>' "$WORK/caller/.github/workflows/deploy.yml" \
  || fail "rewrote another action's ref"
pass "refs of other repos stay untouched"

# --- An existing pin moves to a new commit, and the repo is read from the caller.
"$PIN" --write --url "$URL" --no-image-check main "$WORK/caller" >/dev/null
grep -q "deploy.yml@$second # main\$" "$WORK/caller/.github/workflows/deploy.yml" || fail "existing pin not moved"
grep -q "slipway-backup:$second\$" "$WORK/caller/config/deploy.yml" || fail "existing image pin not moved"
grep -rq "$first" "$WORK/caller" && fail "old SHA left behind"
pass "re-pinning moves every earlier pin"

# --- A ref that does not exist fails and writes nothing.
before="$(snapshot)"
if "$PIN" --write --url "$URL" --no-image-check v9.9.9 "$WORK/caller" >/dev/null 2>&1; then
  fail "unknown ref was accepted"
fi
[ "$(snapshot)" = "$before" ] || fail "unknown ref changed files"
pass "unknown ref fails and changes nothing"

# --- A caller with only placeholders needs --repo, and <owner> is filled in.
make_caller
# sed -i takes different arguments on macOS and Linux.
for f in "$WORK/caller/.github/workflows/deploy.yml" "$WORK/caller/config/deploy.yml"; do
  sed 's#acme/slipway/#<owner>/slipway/#; s#ghcr.io/acme/#ghcr.io/<owner>/#' "$f" >"$WORK/edited"
  cat "$WORK/edited" >"$f"
done
if "$PIN" --url "$URL" --no-image-check "$first" "$WORK/caller" >/dev/null 2>&1; then
  fail "ran without knowing which repo to pin"
fi
"$PIN" --write --repo Acme/slipway --url "$URL" --no-image-check "$first" "$WORK/caller" >/dev/null
grep -q "uses: Acme/slipway/.github/workflows/deploy.yml@$first\$" "$WORK/caller/.github/workflows/deploy.yml" \
  || fail "<owner> placeholder not filled"
grep -q "ghcr.io/acme/slipway-backup:$first\$" "$WORK/caller/config/deploy.yml" \
  || fail "image owner not lowercased for GHCR"
pass "placeholders take the --repo owner, lowercased for GHCR"

# --- A SHA given by hand must be a commit on the default branch.
export TMPDIR="$WORK/tmp"
mkdir -p "$TMPDIR"
make_caller
"$PIN" --write --url "$URL" --no-image-check "$first" "$WORK/caller" >/dev/null || fail "a SHA on the default branch was refused"
grep -q "deploy.yml@$first\$" "$WORK/caller/.github/workflows/deploy.yml" || fail "SHA on the default branch not pinned"
before="$(snapshot)"
for bad in "$unmerged" "$tag_object" 0123456789012345678901234567890123456789; do
  if "$PIN" --write --url "$URL" --no-image-check "$bad" "$WORK/caller" >"$WORK/out" 2>&1; then
    fail "$bad is not a commit on the default branch, but it was accepted"
  fi
  grep -q 'is not a commit on the default branch' "$WORK/out" || fail "wrong reason: $(cat "$WORK/out")"
done
# A hook exports GIT_DIR. The commit below exists in that repo only.
git init -q "$WORK/other"
git -C "$WORK/other" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m other
other="$(git -C "$WORK/other" rev-parse HEAD)"
if GIT_DIR="$WORK/other/.git" "$PIN" --write --url "$URL" --no-image-check "$other" "$WORK/caller" >"$WORK/out" 2>&1; then
  fail "a commit of the repo in GIT_DIR was accepted"
fi
grep -q 'is not a commit on the default branch' "$WORK/out" || fail "wrong reason with GIT_DIR: $(cat "$WORK/out")"
[ "$(snapshot)" = "$before" ] || fail "a refused SHA changed files"
[ -z "$(ls -A "$TMPDIR")" ] || fail "temp files left behind: $(ls -A "$TMPDIR")"
pass "a SHA on the default branch passes. One on another branch, a tag object, an unknown one and one from GIT_DIR are refused"

"$PIN" --write --allow-unmerged --url "$URL" --no-image-check "$unmerged" "$WORK/caller" >/dev/null 2>"$WORK/out" \
  || fail "--allow-unmerged did not let the SHA through"
grep -q '^Warning: --allow-unmerged' "$WORK/out" || fail "--allow-unmerged gave no warning"
grep -q "deploy.yml@$unmerged\$" "$WORK/caller/.github/workflows/deploy.yml" || fail "--allow-unmerged did not pin"
pass "--allow-unmerged pins an unmerged SHA with a warning"

echo "all pin-slipway tests passed"
