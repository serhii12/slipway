#!/usr/bin/env bash
# Usage: tofu output -json | output-summary.sh >>"$GITHUB_STEP_SUMMARY"
#
# Prints Markdown with the values that the owner copies into the repo of an
# app: a table to read and one JSON block to parse. It names three outputs and
# prints no other one, so a new output of the infra code stays out until
# someone adds it here.
#
# An output that is missing, sensitive or of another form gives a note, not an
# error, because the apply is already done. Only input that is not the JSON of
# `tofu output` fails, and then nothing is printed.
#
# `tofu output -json` holds sensitive values in plain text. The errors of jq
# can quote the input, so the script hides them.
set -euo pipefail

# shellcheck disable=SC2016 # The dollar signs belong to jq.
filter='
  def columns: {ts_client_ids: "TS_CLIENT_ID", ts_audiences: "TS_AUDIENCE", backup_buckets: "R2_BUCKET"};
  # A space, a backtick or a pipe could break out of a table cell. Bash drops a
  # NUL from the table that the JSON would keep.
  def plain: type == "string" and . != "" and (test("[\\s`|[:cntrl:]]") | not);
  def fault:
    if . == null then "is missing"
    elif type != "object" or .sensitive != false then "is marked sensitive"
    elif (.value | type) != "object" or (.value | any(to_entries[]; (.key | plain | not) or (.value | plain | not)))
      then "does not map app names to plain text"
    else null end;

  if length == 1 and (.[0] | type) == "object" then .[0] else error("unreadable outputs") end
  | . as $all
  | (columns | keys_unsorted) as $names
  | ($names | map(select($all[.] | fault == null))) as $shown
  | ($shown | map({key: ., value: $all[.].value}) | from_entries) as $values
  | ([$values[] | keys[]] | unique) as $apps
  | "### Values for the app repos",
    "",
    (if $apps != [] then
      "| App | " + ($shown | map("`\(columns[.])`") | join(" | ")) + " |",
      "|---" * (($shown | length) + 1) + "|",
      ($apps[] as $app | "| `\($app)` | " + ($shown | map($values[.][$app] | if . then "`\(.)`" else "-" end) | join(" | ")) + " |"),
      "",
      "A dash means that the app has no such value. An app with its CI turned off has no Tailscale values.",
      ""
    elif $shown != [] then "These outputs name no app.", ""
    else empty end),
    ($names[] | . as $name | $all[.] | fault | select(.) | "Not shown: the output `\($name)` \(.).", ""),
    "```json",
    ($values | tojson),
    "```"
'

if ! summary="$(jq -rs "$filter" 2>/dev/null)"; then
  echo "The input is not the JSON of tofu output." >&2
  exit 1
fi
printf '%s\n' "$summary"
