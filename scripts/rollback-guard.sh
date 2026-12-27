#!/usr/bin/env bash
# Usage: TARGET=<sha> MIGRATIONS_DIR=<dir> [APP_DIR=.] [MARKER='-- contract:']
#        [LIVE_MIGRATION=<value>] [CONFIRM_UNAPPLIED=true] rollback-guard.sh
#
# Run it from the root of the service repo, with the full git history.
# It refuses a rollback to TARGET when a migration that changed between
# TARGET and HEAD can remove or reshape what the old code reads, or can add a
# rule that rejects what the old code writes.
#
# It is a best-effort reader of common migration forms, not a SQL parser. It can
# miss a rule and it can refuse a harmless file. The owner decides.
#
# Known limits:
# - It does not read SQL that a program, a DO block or a function builds from
#   parts, such as format() with the table and the rule as arguments.
# - It does not see a column of a domain type that carries a rule.
# - It allows a foreign key from a new table. Such a key can block a delete of the
#   parent row or a change of the referenced key, depending on its actions.
#   ON DELETE CASCADE deletes the child rows instead. Then roll forward, or drop
#   the constraint by hand.
#
#   MIGRATIONS_DIR     the migrations folder, relative to APP_DIR.
#   LIVE_MIGRATION     the newest migration that the live database applied.
#                      Without it, the guard cannot tell which migrations ran.
#   CONFIRM_UNAPPLIED  true lets the rollback go on when the guard cannot
#                      tell. It never overrides a migration that is known to have run.
set -euo pipefail

[ "${BASH_VERSINFO[0]}" -ge 4 ] || { echo "rollback-guard: needs bash 4 or newer, this is $BASH_VERSION. On macOS, run: brew install bash" >&2; exit 2; }

: "${TARGET:?}"
APP_DIR="${APP_DIR:-.}"
MIGRATIONS_DIR="${MIGRATIONS_DIR:-}"
MARKER="${MARKER:--- contract:}"
LIVE_MIGRATION="${LIVE_MIGRATION:-}"
CONFIRM_UNAPPLIED="${CONFIRM_UNAPPLIED:-false}"

RULES="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/rollback-rules.pl"
if ! command -v perl >/dev/null || ! [ -f "$RULES" ]; then
  echo "rollback-guard: needs perl and rollback-rules.pl next to this script." >&2
  exit 2
fi

refuse() { echo "::error::Rollback refused. $*" >&2; exit 1; }

[[ "$TARGET" =~ ^[0-9a-f]{40}$ ]] || refuse "sha must be a full 40-character commit SHA."
git merge-base --is-ancestor "$TARGET" HEAD 2>/dev/null \
  || refuse "$TARGET is not an earlier commit of this branch."
[ "$TARGET" != "$(git rev-parse HEAD)" ] || refuse "$TARGET is the current commit. Nothing to roll back."

# An empty or wrong path gives an empty diff, and an empty diff looks safe.
[ -n "$MIGRATIONS_DIR" ] || refuse "migrations_dir is empty. Give the folder of the app's migrations."
# cd -P resolves symlinks and dots the same way on macOS and Linux. An empty
# CDPATH keeps cd from looking in other folders.
root="$(pwd -P)"
abs="$(CDPATH='' cd -P -- "$APP_DIR/$MIGRATIONS_DIR" 2>/dev/null && pwd -P)" \
  || refuse "$APP_DIR/$MIGRATIONS_DIR is not a folder in this checkout. Check app_dir and migrations_dir."
case "$abs" in "$root"/?*) path="${abs#"$root"/}" ;; *) refuse "$APP_DIR/$MIGRATIONS_DIR is outside the repo." ;; esac
[ -n "$(git ls-tree -r --name-only HEAD -- "$path/" | head -n 1)" ] \
  || refuse "$path has no files at HEAD. Check app_dir and migrations_dir."

# Case-insensitive, on the whole file joined to one line, so a statement
# split over lines still matches. Comments can match too. That only refuses more.
# These remove or reshape something, so they count on every table. A new rule
# counts on an existing table only, and rollback-rules.pl looks for those.
patterns=(
  '\bdrop\b'
  '\brename\b'
  '\btruncate\b'
  '\balter\s+(column\s+)?\S+\s+(set\s+data\s+)?type\b'
  '\b(drop|remove|rename|change)_[a-z_]+'
  '\btype_\s*='
)

# The leading number of the file name, or of its folder (Prisma). Tools such
# as golang-migrate, goose, Rails, dbmate and sqlx store that number.
migration_id() {
  local file="$1" dir
  dir="$(dirname "$file")"
  if [[ "$(basename "$file")" =~ ^0*([0-9]+) ]]; then
    echo "${BASH_REMATCH[1]}"
  elif [ "$dir" != "$path" ] && [[ "$(basename "$dir")" =~ ^0*([0-9]+) ]]; then
    echo "${BASH_REMATCH[1]}"
  fi
}

# Arbitrary-length integers without leading zeros: true when $1 > $2.
greater() {
  if [ "${#1}" -ne "${#2}" ]; then [ "${#1}" -gt "${#2}" ]; else [[ "$1" > "$2" ]]; fi
}

live_id=""
if [[ "$LIVE_MIGRATION" =~ ^0*([0-9]+) ]]; then live_id="${BASH_REMATCH[1]}"; fi

declare -A seen=()
applied=() unknown=() unapplied=()

check_blob() { # check_blob BLOB FILE COMMIT
  local blob="$1" file="$2" commit="$3" text rules hits="" id p
  # Per file, not per content: two migrations can hold the same text, and
  # one of them may have run while the other did not.
  [ -n "${seen[$blob:$file]:-}" ] && return 0
  seen[$blob:$file]=1
  # A version that TARGET already had ran before TARGET went live.
  [ "$(git rev-parse -q --verify "$TARGET:$file" 2>/dev/null || true)" = "$blob" ] && return 0
  text="$(git cat-file -p "$blob" | tr '\r\n\t' '   ')"
  for p in "${patterns[@]}"; do
    hits+="$(grep -Eio -- "$p" <<<"$text" | head -n 3 | tr '\n' ' ' || true)"
  done
  rules="$(git cat-file -p "$blob" | perl "$RULES" "$file")" \
    || refuse "Cannot search $file at ${commit:0:12} for new rules."
  hits+="$(head -n 3 <<<"$rules" | tr '\n' ' ')"
  if grep -qiF -- "$MARKER" <<<"$text"; then hits+="[$MARKER] "; fi
  [ -n "${hits// /}" ] || return 0
  local entry="$file at ${commit:0:12}: ${hits% }"
  id="$(migration_id "$file")"
  if [ -z "$id" ] || [ -z "$live_id" ]; then
    unknown+=("$entry")
  elif greater "$id" "$live_id"; then
    unapplied+=("$entry")
  else
    applied+=("$entry")
  fi
}

# Every commit, not only the two ends: a migration that was added and then
# squashed away between TARGET and HEAD still ran in production.
# -z, because git quotes a path that has a non-ASCII or special character,
# and a quoted path names no blob. A changed migration that cannot be read
# refuses: skipping it would look the same as a safe migration.
# Each git list goes to a variable or a file first. A loop that reads from
# <(git ...) never sees git fail, and a short list would look like a safe one.
commits="$(git rev-list "$TARGET..HEAD")" || refuse "Cannot list the commits from $TARGET to HEAD."
changes="$(mktemp)"
trap 'rm -f "$changes"' EXIT
while read -r commit; do
  [ -n "$commit" ] || continue
  git diff-tree -r -m --no-renames --no-commit-id --name-status -z "$commit" -- "$path/" >"$changes" \
    || refuse "Cannot list the migrations that ${commit:0:12} changed."
  while IFS= read -r -d '' status && IFS= read -r -d '' file; do
    if [ "$status" = D ]; then
      found=false
      for parent in $(git rev-parse "$commit^@"); do
        if blob="$(git rev-parse -q --verify "$parent:$file" 2>/dev/null)"; then
          found=true
          check_blob "$blob" "$file" "$parent"
        fi
      done
      $found || refuse "Cannot read the removed migration $file before ${commit:0:12}."
    else
      blob="$(git rev-parse -q --verify "$commit:$file" 2>/dev/null)" \
        || refuse "Cannot read the migration $file at ${commit:0:12}."
      check_blob "$blob" "$file" "$commit"
    fi
  done <"$changes"
done <<<"$commits"

list() { local x; for x in "$@"; do echo "  $x"; done; }

if [ "${#applied[@]}" -gt 0 ]; then
  echo "The live database applied migration ${LIVE_MIGRATION}. These changed after $TARGET and already ran:" >&2
  list "${applied[@]}" >&2
  refuse "The code at $TARGET can break on this schema. Fix forward with a new commit."
fi
if [ "${#unknown[@]}" -gt 0 ]; then
  echo "These migrations changed after $TARGET, and the guard cannot tell if they ran:" >&2
  list "${unknown[@]}" >&2
  if [ "$CONFIRM_UNAPPLIED" != true ]; then
    refuse "Set host so the workflow reads the live schema version. If you checked that none of them ran, set confirm_unapplied_migrations to true."
  fi
  echo "::warning::confirm_unapplied_migrations is true. The rollback goes on, on your word that none of these ran."
  exit 0
fi
if [ "${#unapplied[@]}" -gt 0 ]; then
  echo "These migrations changed after $TARGET, but the live database (at ${LIVE_MIGRATION}) never applied them:"
  list "${unapplied[@]}"
fi
echo "No migration that ran after $TARGET can break the old code."
