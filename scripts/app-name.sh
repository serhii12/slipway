# shellcheck shell=bash
# The name rules of an app, for the scripts that take one. Source this file.
# The deploy, rollback and drill workflows hold a copy of the first two rules,
# because they check the name before any checkout. tests/new-app.sh compares
# this file with the deploy workflow.

# app_name_problem NAME: prints why NAME cannot be an app. Prints nothing for a good name.
app_name_problem() {
  local app="$1" db="${1//-/_}"
  if ! [[ "$app" =~ ^[a-z][a-z0-9-]{0,39}$ ]]; then
    echo "APP must be lowercase letters, digits and dashes, and start with a letter."
    return
  fi
  case "$app" in
    *-app|*-owner|*-backup)
      echo "APP must not end in -app, -owner or -backup. The group role of $app would be $db, the name of a login role of the app ${app%-*}."
      return ;;
  esac
  case "$db" in
    postgres|template0|template1|pg|pg_*) echo "$db is a name that Postgres reserves." ;;
  esac
}

# platform_name_problem NAME: prints which part of the platform has NAME already.
platform_name_problem() {
  case "$1" in
    infra|infra-plan)
      echo "$1 is taken. tag:ci-$1 is the Tailscale tag of an infra runner." ;;
    infisical)
      echo "$1 is taken. A self-hosted Infisical uses the bucket <prefix>-infisical." ;;
    # Kamal finds the containers of an app by the label service=<app>. The
    # shared accessories carry these names in that label, so a deploy of such an
    # app could prune the Postgres of every app.
    platform|platform-db|platform-otel)
      echo "$1 is taken. It names the shared Postgres and collector of each server." ;;
    kamal-proxy)
      echo "$1 is taken. It names the proxy container of each server." ;;
    slipway-*)
      echo "Names that start with slipway- are taken. The platform uses them for Infisical projects, containers and images." ;;
  esac
}
