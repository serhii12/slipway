#!/usr/bin/env bash
# Usage: TARGET=<sha> MIGRATIONS_DIR=<dir> [APP_DIR=.] [MARKER='-- contract:']
#        [LIVE_MIGRATION=<value>] [CONFIRM_UNAPPLIED=true] rollback-guard.sh
#
# Run it from the root of the service repo, with the full git history.
# It refuses a rollback to TARGET when a migration that changed between
# TARGET and HEAD can remove or reshape what the old code reads.
#   MIGRATIONS_DIR     the migrations folder, relative to APP_DIR.
#   LIVE_MIGRATION     the newest migration that the live database applied.
#                      Without it, the guard cannot tell which migrations ran.
#   CONFIRM_UNAPPLIED  true lets the rollback go on when the guard cannot
#                      tell. It never overrides a migration that is known to have run.
set -euo pipefail

: "${TARGET:?}"
APP_DIR="${APP_DIR:-.}"
MIGRATIONS_DIR="${MIGRATIONS_DIR:-}"
MARKER="${MARKER:--- contract:}"
LIVE_MIGRATION="${LIVE_MIGRATION:-}"
CONFIRM_UNAPPLIED="${CONFIRM_UNAPPLIED:-false}"

refuse() { echo "::error::Rollback refused. $*" >&2; exit 1; }

[[ "$TARGET" =~ ^[0-9a-f]{40}$ ]] || refuse "sha must be a full 40-character commit SHA."
git merge-base --is-ancestor "$TARGET" HEAD 2>/dev/null \
  || refuse "$TARGET is not an earlier commit of this branch."
[ "$TARGET" != "$(git rev-parse HEAD)" ] || refuse "$TARGET is the current commit. Nothing to roll back."

# An empty or wrong path gives an empty diff, and an empty diff looks safe.
[ -n "$MIGRATIONS_DIR" ] || refuse "migrations_dir is empty. Give the folder of the app's migrations."
path="$(realpath -m --relative-to=. -- "$APP_DIR/$MIGRATIONS_DIR")"
case "$path" in .|..|../*|/*) refuse "$APP_DIR/$MIGRATIONS_DIR is outside the repo." ;; esac
[ -n "$(git ls-tree -r --name-only HEAD -- "$path/" | head -n 1)" ] \
  || refuse "$path has no files at HEAD. Check app_dir and migrations_dir."

# Case-insensitive, on the whole file joined to one line, so a statement
# split over lines still matches. Comments can match too. That only refuses more.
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
  local blob="$1" file="$2" commit="$3" text hits="" id p
  [ -n "${seen[$blob]:-}" ] && return 0
  seen[$blob]=1
  # A version that TARGET already had ran before TARGET went live.
  [ "$(git rev-parse -q --verify "$TARGET:$file" 2>/dev/null || true)" = "$blob" ] && return 0
  text="$(git cat-file -p "$blob" | tr '\r\n\t' '   ')"
  for p in "${patterns[@]}"; do
    hits+="$(grep -Eio -- "$p" <<<"$text" | head -n 3 | tr '\n' ' ' || true)"
  done
  if grep -qiF -- "$MARKER" <<<"$text"; then hits+="[$MARKER] "; fi
  [ -n "$hits" ] || return 0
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
while read -r commit; do
  while IFS=$'\t' read -r status file; do
    if [ "$status" = D ]; then
      for parent in $(git rev-parse "$commit^@"); do
        blob="$(git rev-parse -q --verify "$parent:$file" 2>/dev/null)" && check_blob "$blob" "$file" "$parent"
      done
    else
      blob="$(git rev-parse -q --verify "$commit:$file" 2>/dev/null)" && check_blob "$blob" "$file" "$commit"
    fi
  done < <(git diff-tree -r -m --no-renames --no-commit-id --name-status "$commit" -- "$path/")
done < <(git rev-list "$TARGET..HEAD")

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
