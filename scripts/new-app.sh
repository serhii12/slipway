#!/usr/bin/env bash
# Usage: new-app.sh APP --target DIR --repo OWNER/REPO --hostname NAME --server NAME
#          --bucket-prefix PREFIX --backup-account-id ID
#          --migrate-command COMMAND --migrations-dir DIR
#          --migrations-table TABLE --migrations-column COLUMN
#          --slipway-repo OWNER/REPO --slipway-ref REF [option...]
#
# Does the file work for a new app: it copies templates/service/ into the
# service repo, fills in the values, pins Slipway and prints the entry for
# apps.auto.tfvars.json of the infra repo. It is a dry run unless you pass
# --write. It reads no secret, and it changes nothing outside DIR. Run it on a
# checkout that nothing else changes at the same moment. It looks for symlinks
# before each write, and it cannot hold the folder still in between.
#
#   APP                   the Kamal service name
#   --target              the top folder of a git checkout of the service repo
#   --repo                the service repo on GitHub. gh reads its IDs and visibility
#   --hostname            the public host name, for example shop.example.com
#   --server              the server, as in servers of terraform.tfvars
#   --bucket-prefix       backup_bucket_prefix of terraform.tfvars
#   --backup-account-id   cloudflare_backup_account_id of terraform.tfvars
#   --migrate-command     the command in the image that applies every pending
#                         migration and exits. The hook splits it on spaces
#   --migrations-dir      the folder of the migrations, relative to DIR
#   --migrations-table    the table where your migration tool keeps its versions
#   --migrations-column   the version column. templates/service/config/deploy.yml
#                         lists the table and the column of common tools
#   --slipway-repo        the Slipway repo, as slipway_repo of terraform.tfvars
#   --slipway-ref         the tag, branch or full SHA to pin. Run this script from
#                         a checkout of the same commit, so the templates fit
#
# Options:
#   --migrations-schema   default public
#   --age-recipient       the public age key of the app. Without it, the
#                         placeholder stays and the script says so
#   --attest true|false   needed only when the script cannot tell. GitHub signs
#                         images of a private repo only on Enterprise Cloud
#   --overwrite           replace files in DIR that differ
#   --write               write the files
#   --slipway-url, --no-image-check, --allow-unmerged
#                         go to pin-slipway.sh. The first is its --url
#
# Network: gh reads the service repo. The pin step asks the Slipway repo on
# GitHub for the commit. Without --no-image-check, it also asks GHCR for the
# backup image and, when gh is signed in, GitHub for the attestation of it.
set -euo pipefail

[ "${BASH_VERSINFO[0]}" -ge 4 ] || { echo "new-app: needs bash 4 or newer, this is $BASH_VERSION. On macOS, run: brew install bash" >&2; exit 2; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/app-name.sh
. "$ROOT/scripts/app-name.sh"

usage() { sed -n '2,45p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-2}"; }
die() { echo "new-app: $*" >&2; exit 1; }
warn() { echo "Warning: $*" >&2; }

target="" repo="" hostname="" server="" bucket_prefix="" account_id=""
migrate_command="" migrations_dir="" migrations_table="" migrations_column="" migrations_schema=public
slipway_repo="" slipway_ref="" age_recipient="" attest=""
overwrite=false
write=false
pin_flags=()
args=()
while [ $# -gt 0 ]; do
  case "$1" in
    --target) target="${2:?--target needs a folder}"; shift ;;
    --repo) repo="${2:?--repo needs OWNER/REPO}"; shift ;;
    --hostname) hostname="${2:?--hostname needs a host name}"; shift ;;
    --server) server="${2:?--server needs a name}"; shift ;;
    --bucket-prefix) bucket_prefix="${2:?--bucket-prefix needs a prefix}"; shift ;;
    --backup-account-id) account_id="${2:?--backup-account-id needs an ID}"; shift ;;
    --migrate-command) migrate_command="${2:?--migrate-command needs a command}"; shift ;;
    --migrations-dir) migrations_dir="${2:?--migrations-dir needs a folder}"; shift ;;
    --migrations-table) migrations_table="${2:?--migrations-table needs a name}"; shift ;;
    --migrations-column) migrations_column="${2:?--migrations-column needs a name}"; shift ;;
    --migrations-schema) migrations_schema="${2:?--migrations-schema needs a name}"; shift ;;
    --slipway-repo) slipway_repo="${2:?--slipway-repo needs OWNER/REPO}"; shift ;;
    --slipway-ref) slipway_ref="${2:?--slipway-ref needs a tag, a branch or a SHA}"; shift ;;
    --age-recipient) age_recipient="${2:?--age-recipient needs a public key}"; shift ;;
    --attest) attest="${2:?--attest needs true or false}"; shift ;;
    --slipway-url) pin_flags+=(--url "${2:?--slipway-url needs a git URL}"); shift ;;
    --no-image-check|--allow-unmerged) pin_flags+=("$1") ;;
    --overwrite) overwrite=true ;;
    --write) write=true ;;
    -h|--help) usage 0 ;;
    -*) echo "Unknown flag: $1" >&2; usage ;;
    *) args+=("$1") ;;
  esac
  shift
done
[ "${#args[@]}" -eq 1 ] || usage
app="${args[0]}"

problem="$(app_name_problem "$app")"
[ -n "$problem" ] || problem="$(platform_name_problem "$app")"
[ -z "$problem" ] || die "$problem"

missing=()
need() { [ -n "$2" ] || missing+=("$1"); }
need --target "$target"
need --repo "$repo"
need --hostname "$hostname"
need --server "$server"
need --bucket-prefix "$bucket_prefix"
need --backup-account-id "$account_id"
need --migrate-command "$migrate_command"
need --migrations-dir "$migrations_dir"
need --migrations-table "$migrations_table"
need --migrations-column "$migrations_column"
need --slipway-repo "$slipway_repo"
need --slipway-ref "$slipway_ref"
[ "${#missing[@]}" -eq 0 ] || die "missing: ${missing[*]}. Run with --help to see what each one is."

for tool in git gh jq patch; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is not installed."
done

# Every value below goes into YAML, a shell script or a sed command. These
# character sets need no escaping in any of them.
repo_re='^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$'
[[ "$repo" =~ $repo_re ]] || die "--repo must be OWNER/REPO."
[[ "$slipway_repo" =~ $repo_re ]] || die "--slipway-repo must be OWNER/REPO."
[[ "$slipway_ref" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || die "--slipway-ref must be a tag, a branch or a SHA, of letters, digits, dots, dashes, underscores and slashes."
label='[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?'
[[ "$hostname" =~ ^($label\.)+[a-z]([a-z0-9-]{0,61}[a-z0-9])?$ && "${#hostname}" -le 253 ]] \
  || die "--hostname must be a lowercase host name such as shop.example.com, without https:// or a path."
[[ "$server" =~ ^[a-z0-9]([a-z0-9-]{0,40}[a-z0-9])?$ ]] || die "--server must be a server name: lowercase letters, digits and dashes."
bucket="$bucket_prefix-$app"
[[ "$bucket" =~ ^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$ ]] \
  || die "The bucket would be $bucket. R2 bucket names are 3 to 63 lowercase letters, digits and dashes. Check --bucket-prefix."
[[ "$account_id" =~ ^[0-9a-f]{32}$ ]] || die "--backup-account-id must be a Cloudflare account ID: 32 characters of 0-9 and a-f."
[[ "$migrate_command" =~ ^[A-Za-z0-9_./][A-Za-z0-9_./:=@%+,\ -]*$ ]] \
  || die "--migrate-command must be a program and its arguments. The hook splits it on spaces and runs no shell, so quotes, variables and operators do not work. Put such a command in a script in the image."
# The rollback guard refuses the top folder of the repo, so a plain dot fails
# every rollback.
[[ "$migrations_dir" =~ ^[A-Za-z0-9_.][A-Za-z0-9_./-]*$ && "/$migrations_dir/" != *//* && "/$migrations_dir/" != */./* && "/$migrations_dir/" != */../* ]] \
  || die "--migrations-dir must be a folder below the top of the repo, such as db/migrate, without . or .. in it."
name_re='^[A-Za-z_][A-Za-z0-9_]*$'
[[ "$migrations_schema" =~ $name_re ]] || die "--migrations-schema must be letters, digits and underscores."
[[ "$migrations_table" =~ $name_re ]] || die "--migrations-table must be letters, digits and underscores. Name the schema with --migrations-schema."
[[ "$migrations_column" =~ $name_re ]] || die "--migrations-column must be letters, digits and underscores."
# The message leaves the value out, because someone can paste the secret half here.
[ -z "$age_recipient" ] || [[ "$age_recipient" =~ ^age1[0-9a-z]{58,}$ ]] || die "--age-recipient must be the public key, which starts with age1."
case "$attest" in ""|true|false) ;; *) die "--attest must be true or false." ;; esac

# A git hook exports GIT_DIR and its like. They win over git -C, so the checks
# below would read the caller's repo.
# shellcheck disable=SC2046 # one variable name per word
unset $(git rev-parse --local-env-vars)

# A command substitution drops a newline at the end, so such a name would turn
# into the name of another folder.
[[ "$target" != *[[:cntrl:]]* ]] || die "--target must not hold a control character."
[ -d "$target" ] || die "No such folder: $target"
# cd -P reads .. after a symlink as the kernel does. So the checks below see the
# folder that a write would reach.
dir="$(CDPATH='' cd -P -- "$target" && pwd -P)"
[ "$dir" -ef "$target" ] || die "Cannot resolve $target to one folder."
[ "$(git -C "$dir" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] || die "$target is not a git checkout."
# GitHub reads workflows from the top folder only.
[ -z "$(git -C "$dir" rev-parse --show-cdup)" ] || die "$target is not the top folder of its git checkout."

# From git, so that an editor's or the Finder's leftovers are not copied.
mapfile -t files < <(git -C "$ROOT/templates/service" ls-files)
[ "${#files[@]}" -gt 0 ] || die "Found no templates. Run this from a git checkout of Slipway."

# check_path FILE: no part of the path of FILE in the target may be a symlink.
check_path() {
  local file="$1" path="$dir" part parts
  IFS=/ read -r -a parts <<<"$file"
  for part in "${parts[@]}"; do
    path="$path/$part"
    [ ! -L "$path" ] || die "${path#"$dir"/} is a symlink in $target. A read or a write could land outside the checkout. Replace it with a real file or folder. Nothing was written through it."
    if [ "$path" = "$dir/$file" ]; then
      [ ! -e "$path" ] || [ -f "$path" ] || die "$file exists in $target and is not a file."
    else
      [ ! -e "$path" ] || [ -d "$path" ] || die "${path#"$dir"/} exists in $target and is not a folder."
    fi
  done
}
check_paths() { local file; for file in "${files[@]}"; do check_path "$file"; done; }
# Before gh and git run, so a bad target costs no call.
check_paths

info="$(gh api "repos/$repo")" || die "gh cannot read $repo. Check the name, and run gh auth login if gh is not signed in."
# jq fails on an answer that is not JSON, and a missing ID turns into null here.
repo_id="$(jq -r '"\(.owner.login)@\(.owner.id)/\(.name)@\(.id)"' <<<"$info")" || die "gh gave no JSON for $repo."
# The same rule as ci_apps in infra/modules/tailnet/variables.tf.
[[ "$repo_id" =~ ^[A-Za-z0-9-]+@[0-9]+/[A-Za-z0-9._-]+@[0-9]+$ ]] \
  || die "GitHub gave no owner ID or repo ID for $repo: $repo_id. Trust rules need OWNER@OWNER_ID/REPO@REPO_ID."
owner="${repo_id%%@*}"
name="${repo_id#*/}"; name="${name%@*}"
# GitHub answers for the old name of a renamed repo too.
[ "${owner,,}/${name,,}" = "${repo,,}" ] || die "GitHub calls $repo now $owner/$name. Pass --repo $owner/$name."

# A repo from before 15 July 2026 can still get tokens without IDs. Then no
# trust rule of Slipway matches it, and the first deploy fails.
if prefix="$(gh api "repos/$repo/actions/oidc/customization/sub" 2>/dev/null | jq -er .sub_claim_prefix 2>/dev/null)"; then
  subject="${prefix#repo:}"
  [ "${subject%%:*}" = "$repo_id" ] \
    || die "GitHub puts $prefix in the OIDC subject of $repo, not $repo_id. Turn on the immutable subject first. README.md, \"Find the OIDC subject of a repo\", says how."
else
  warn "gh could not read the OIDC subject prefix of $repo. Compare it by hand, as README.md, \"Find the OIDC subject of a repo\", says."
fi

branch="$(jq -r '.default_branch // "main"' <<<"$info")"
[ "$branch" = main ] || warn "The default branch of $repo is $branch. The workflows and the trust rules know main only."

visibility="$(jq -r '.visibility // "unknown"' <<<"$info")"
if [ -z "$attest" ]; then
  # A personal account cannot be on Enterprise Cloud. For an organization, the
  # repo does not say which plan it has.
  case "$visibility/$(jq -r '.owner.type // "unknown"' <<<"$info")" in
    public/*) attest=true ;;
    private/User) attest=false ;;
    *) die "$repo is $visibility, and the script cannot tell if $owner is on GitHub Enterprise Cloud. Pass --attest true if it is, or --attest false if it is not." ;;
  esac
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
stage="$WORK/stage"

# YAML reads a bare no, on or 12 as something other than text.
yaml() {
  case "${1,,}" in
    true|false|yes|no|on|off|null|y|n|[0-9._+-]*) printf '"%s"' "$1" ;;
    *) printf '%s' "$1" ;;
  esac
}

server_yaml="$(yaml "$server")"
for file in "${files[@]}"; do
  mkdir -p "$stage/$(dirname "$file")"
  # pin-slipway.sh fills <owner>/slipway only for a repo with the name slipway,
  # so the name of a fork goes in here.
  sed -E \
    -e "s#<owner>/slipway/#$slipway_repo/#g" \
    -e "s#ghcr\\.io/<owner>/slipway-backup#ghcr.io/${slipway_repo,,}-backup#g" \
    -e "s#^image: <owner>/<app>\$#image: ${owner,,}/$app#" \
    -e "s#^( *host: )<app>\\.example\\.com\$#\\1$(yaml "$hostname")#" \
    -e "s#^( *username: )<owner>\$#\\1$(yaml "$owner")#" \
    -e "s#<app>\\.example\\.com#$hostname#g" \
    -e "s#<project>-prod-backups-<app>#$bucket#g" \
    -e "s#<backup-account-id>#$account_id#g" \
    -e "s#<age-public-key>#${age_recipient:-<age-public-key>}#g" \
    -e "s#<migrate-command>#$migrate_command#g" \
    -e "s#<migrations-dir>#$(yaml "$migrations_dir")#g" \
    -e "s#^( *MIGRATIONS_SCHEMA: ).*#\\1$(yaml "$migrations_schema")#" \
    -e "s#^( *MIGRATIONS_TABLE: ).*#\\1$(yaml "$migrations_table")#" \
    -e "s#^( *MIGRATIONS_COLUMN: ).*#\\1$(yaml "$migrations_column")#" \
    -e "s#^( *- )prod-1( |\$)#\\1$server_yaml\\2#" \
    -e "s#^( *host: )prod-1\$#\\1$server_yaml#" \
    -e "s#^( *attest: )true\$#\\1$attest#" \
    -e "s#^( *(service|app|APP|OTEL_SERVICE_NAME): )<app>\$#\\1$(yaml "$app")#" \
    -e "s#<app>#$app#g" \
    -e "s#<owner>#$owner#g" \
    "$ROOT/templates/service/$file" >"$stage/$file"
done

# The pins go into the temp copy, never straight into the checkout. So a pin
# that fails writes nothing, and other files of the service repo stay as they are.
pin() { (cd "$stage" && "$ROOT/scripts/pin-slipway.sh" "$@" ${pin_flags[@]+"${pin_flags[@]}"} --repo "$slipway_repo" "$slipway_ref" .); }
echo "== Pin preview"
pin >"$WORK/preview" || { cat "$WORK/preview"; die "pin-slipway.sh failed. Nothing was written."; }
grep -v '^Dry run\.' "$WORK/preview"
if $write; then
  pin --write >"$WORK/pinned" 2>&1 || { cat "$WORK/pinned" >&2; die "pin-slipway.sh failed. Nothing was written."; }
else
  # A dry run must compare whole files too, or it could not tell that a second
  # run has nothing to do.
  (cd "$stage" && patch -s -p0 <"$WORK/preview") || die "The pin preview does not apply to the temp copy."
fi

# A placeholder that a later template adds must not reach a service repo
# unseen. <db> stays: the comments and one message of the hook use it as a word.
left=()
for file in "${files[@]}"; do
  while read -r found; do
    case "$found" in
      "<db>") ;;
      "<age-public-key>") left+=("$file: $found") ;;
      *) die "$file still has $found. This script does not know that placeholder. Nothing was written." ;;
    esac
  done < <(sed -E 's/(^|[[:space:]])#.*$//' "$stage/$file" | grep -oE '<[a-z][a-z_-]*>' || true)
done

# gh and git ran since the first check. A link that appeared in between must
# not be read or written through.
check_paths

echo
echo "== Files in $dir"
changed=()
blocked=()
hidden=false
for file in "${files[@]}"; do
  dest="$dir/$file"
  if [ ! -e "$dest" ]; then
    state=new
  elif ! cmp -s "$stage/$file" "$dest"; then
    state=differs
    hidden=true
    $overwrite || blocked+=("$file")
  elif [ -x "$ROOT/templates/service/$file" ] && [ ! -x "$dest" ]; then
    state="not executable"
  else
    echo "unchanged: $file"
    continue
  fi
  changed+=("$file")
  echo "$state: $file"
  # The text of a file that exists never reaches the output. It can hold a secret.
  $write || [ "$state" != new ] || diff -u --label /dev/null --label "$file" /dev/null "$stage/$file" || true
done
! $hidden || echo "The output leaves out the text of a file that exists. After a run with --write --overwrite, git diff shows the change."
if [ "${#blocked[@]}" -gt 0 ]; then
  die "These files exist and differ: ${blocked[*]}. Nothing was written. Pass --overwrite to replace them."
fi

if [ "${#changed[@]}" -eq 0 ]; then
  echo "Nothing to change."
elif $write; then
  for file in "${changed[@]}"; do
    dest="$dir/$file"
    check_path "$file"
    mkdir -p "$(dirname "$dest")"
    # A rename replaces the name itself. A write into the old file would also
    # change a hard link to it somewhere else.
    tmp="$(mktemp "$dest.XXXXXX")"
    mode=0644
    [ ! -x "$ROOT/templates/service/$file" ] || mode=0755
    if ! { cat "$stage/$file" >"$tmp" && chmod "$mode" "$tmp" && mv -f "$tmp" "$dest"; }; then
      rm -f "$tmp"
      die "Cannot write $file. Files before it in the list above are written."
    fi
  done
  echo "Written."
else
  echo "Dry run. Run again with --write to apply."
fi

echo
echo "attest is $attest. $repo is $visibility."
for item in ${left[@]+"${left[@]}"}; do
  echo "Left for you: $item"
done
[ -d "$dir/$migrations_dir" ] || warn "$migrations_dir does not exist in $target yet. A rollback refuses to run without it."

echo
echo "== Entry for apps in apps.auto.tfvars.json of the infra repo"
jq -n --arg name "$app" --arg hostname "$hostname" --arg server "$server" --arg repo "$repo_id" \
  '{name: $name, hostname: $hostname, server: $server, repo: $repo, ci_enabled: true}'

# A second pair would give the drill a secret key that fits no dump.
age_step="Skip step 7. You passed the public age key, so use the pair that it belongs to and create no other. Its secret key line goes into the project $app-drill in step 9."
[ -n "$age_recipient" ] || age_step="Create the age key pair for this app (step 7). Put the public key in AGE_RECIPIENT in config/deploy.yml before the merge."
cat <<STEPS

== What you do next. The step numbers are those of README.md, "Adopt Slipway in a new service"
1. Read the files. Check the port 3000, the health check and the memory limit in config/deploy.yml. Give the drill an hour of its own in restore-drill.yml. The repo needs a workflow with the name ci.
2. Add the entry above to the infra repo and merge it (step 5).
3. Create the R2 token for the bucket $bucket only (step 6).
4. $age_step
5. Create the two Healthchecks.io checks, and the Infisical projects and identities (steps 8 to 12). The subject is repo:$repo_id:ref:refs/heads/main
6. Set the GitHub variables of $repo (step 13).
7. Make the database and its roles with scripts/app-database.sh $app (step 16). Boot the backup accessory (step 17).
8. Merge the files to main. Then run the deploy workflow by hand with first_deploy (steps 18 and 19).
9. Check the release, run the restore drill after the first nightly backup and add the UptimeRobot check (steps 20 to 22).
STEPS
