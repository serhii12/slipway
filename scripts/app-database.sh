#!/usr/bin/env bash
# Usage: app-database.sh [--container NAME] [--connection-limit N]
#          [--statement-timeout TIME] [--idle-in-transaction-timeout TIME] APP
#
# Creates or updates the database and the roles of one app on the shared
# Postgres of a server. Every statement checks first, so a second run
# changes only the passwords, the two timeouts and the connection limit, to
# the values of that run. Run it from a machine on the tailnet, with the
# app's three URLs from its Infisical project:
#
#   DOCKER_HOST=ssh://deploy@<server> infisical run --env=prod \
#     --projectId=<id of project <app>> -- scripts/app-database.sh <app>
#
#   MIGRATE_DATABASE_URL  <db>_owner   owns the database and the schema, runs migrations
#   DATABASE_URL          <db>_app     SELECT, INSERT, UPDATE, DELETE only, no BYPASSRLS
#   BACKUP_DATABASE_URL   <db>_backup  SELECT only, BYPASSRLS, for pg_dump
#
# <db> is APP with dashes changed to underscores. Each URL is
# postgres://<role>:<password>@platform-db:5432/<db>?sslmode=require, and each
# password is at least 24 characters of A-Z, a-z, 0-9, dot, dash, underscore
# or tilde (openssl rand -hex 32 gives one). Those characters need no
# escaping in a URL or in SQL.
#
# APP must not end in -app, -owner or -backup: its group role would have the
# name of a login role of another app.
#
#   --statement-timeout            default 60s, for <db>_app only
#   --idle-in-transaction-timeout  default 5min, for <db>_app only
# TIME is a number with ms, s, min or h, for example 90s. 0 turns the timeout
# off. Every run sets both and the connection limit, so pass a non-default
# value on every run.
# A new value applies to new connections only.
#
# The SQL goes to `docker exec -u postgres <container> psql` on stdin, over
# the socket inside the container. No password is in a command line or in
# OpenTofu state, and Postgres needs no superuser login over the network.
set -euo pipefail

usage() { sed -n '2,36p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-2}"; }

container=platform-db
db_limit=30
statement_timeout=60s
idle_timeout=5min
args=()
while [ $# -gt 0 ]; do
  case "$1" in
    --container) container="${2:?--container needs a name}"; shift ;;
    --connection-limit) db_limit="${2:?--connection-limit needs a number}"; shift ;;
    --statement-timeout) statement_timeout="${2:?--statement-timeout needs a time}"; shift ;;
    --idle-in-transaction-timeout) idle_timeout="${2:?--idle-in-transaction-timeout needs a time}"; shift ;;
    -h|--help) usage 0 ;;
    -*) echo "Unknown flag: $1" >&2; usage ;;
    *) args+=("$1") ;;
  esac
  shift
done
[ "${#args[@]}" -eq 1 ] || usage
app="${args[0]}"

die() { echo "app-database: $*" >&2; exit 1; }

[[ "$app" =~ ^[a-z][a-z0-9-]{0,39}$ ]] || die "APP must be lowercase letters, digits and dashes, and start with a letter."
case "$app" in
  *-app|*-owner|*-backup)
    die "APP must not end in -app, -owner or -backup. The group role of $app would be ${app//-/_}, the name of a login role of the app ${app%-*}." ;;
esac
db="${app//-/_}"
case "$db" in
  postgres|template0|template1|pg|pg_*) die "$db is a name that Postgres reserves." ;;
esac
[[ "$db_limit" =~ ^[1-9][0-9]{0,3}$ ]] || die "--connection-limit must be a number from 1 to 9999."
[[ "$container" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || die "--container must be a container name."

# The digit counts keep every value under the Postgres maximum of 2147483647 ms,
# so a bad value fails here and not halfway through the SQL.
time_re='^(0|[1-9][0-9]{0,6}ms|[1-9][0-9]{0,5}s|[1-9][0-9]{0,3}min|[1-9][0-9]?h)$'
[[ "$statement_timeout" =~ $time_re ]] || die "--statement-timeout must be 0 or a number with ms, s, min or h, for example 60s."
[[ "$idle_timeout" =~ $time_re ]] || die "--idle-in-transaction-timeout must be 0 or a number with ms, s, min or h, for example 5min."

# parse NAME ROLE VAR: checks the URL in $NAME and puts its password in VAR.
# Never call it in $(...). A subshell would lose host_port, and then the
# check that all three URLs name one server could not fire.
host_port="" owner_pw="" app_pw="" backup_pw=""
parse() {
  local name="$1" role="$2" var="$3" url="${!1:-}"
  [ -n "$url" ] || die "$name is empty. Run this under infisical run for the project of $app."
  # No control character or space in the query: read stops at a newline, and
  # libpq does not, so the loop below would miss what comes after it.
  local re='^postgres(ql)?://([a-z0-9_]+):([A-Za-z0-9._~-]+)@([A-Za-z0-9.-]+)(:[0-9]+)?/([a-z0-9_]+)\?([^[:cntrl:][:space:]]*)$'
  [[ "$url" =~ $re ]] || die "$name is not postgres://<role>:<password>@<host>:<port>/<db>?sslmode=require with the allowed password characters."
  local user="${BASH_REMATCH[2]}" pass="${BASH_REMATCH[3]}" hp="${BASH_REMATCH[4]}${BASH_REMATCH[5]:-:5432}" dbname="${BASH_REMATCH[6]}" query="${BASH_REMATCH[7]}"
  [ "$user" = "$role" ] || die "$name logs in as $user. It must log in as $role."
  [ "$dbname" = "$db" ] || die "$name names the database $dbname. It must name $db."
  # libpq lets a query parameter replace the host, the port, the user and the
  # database of the URL. It decodes %XX in a name too. The checks above would
  # then prove nothing about where the app connects.
  local params=() param key sslmodes=0
  IFS='&' read -r -a params <<<"$query"
  for param in ${params[@]+"${params[@]}"}; do
    key="${param%%=*}"
    [[ "$param" == *=* && "$key" =~ ^[a-z_]+$ ]] || die "$name has a query parameter whose name is not lowercase letters and underscores."
    case "$key" in
      host|hostaddr|port|user|dbname|password|passfile|service|servicefile|requiressl)
        die "$name sets $key in its query. That replaces a part of the URL that this script checks." ;;
      sslmode) sslmodes=$((sslmodes + 1)) ;;
    esac
  done
  [ "$sslmodes" -le 1 ] || die "$name sets sslmode more than once."
  [[ "&$query&" =~ \&sslmode=(require|verify-ca|verify-full)\& ]] || die "$name has no sslmode=require. The server refuses connections without TLS."
  [ "${#pass}" -ge 24 ] || die "The password in $name is shorter than 24 characters."
  if [ -z "$host_port" ]; then
    host_port="$hp"
  elif [ "$host_port" != "$hp" ]; then
    die "$name names $hp, but another URL names $host_port. All three must name the same server."
  fi
  printf -v "$var" '%s' "$pass"
}
parse MIGRATE_DATABASE_URL "${db}_owner" owner_pw
parse DATABASE_URL "${db}_app" app_pw
parse BACKUP_DATABASE_URL "${db}_backup" backup_pw
[ "$owner_pw" != "$app_pw" ] && [ "$owner_pw" != "$backup_pw" ] && [ "$app_pw" != "$backup_pw" ] \
  || die "The three roles must have three different passwords."

echo "Setting up database $db and its roles in $container${DOCKER_HOST:+ on $DOCKER_HOST}"

# Every value was checked above against a character set that needs no
# quoting, so the \set lines below cannot break out of their quotes.
# printf is a shell builtin, so the passwords are in no command line. They stay
# out of the here-document, which bash can write to a temp file.
{
printf "\\set %s '%s'\n" owner_pw "$owner_pw" app_pw "$app_pw" backup_pw "$backup_pw"
cat <<SQL
-- A slow CREATE ROLE must not write its password to the log.
SET log_statement = 'none';
SET log_min_duration_statement = -1;
-- A second run grants memberships that exist already. That is not news.
SET client_min_messages = warning;
\set db '$db'
\set owner '${db}_owner'
\set app '${db}_app'
\set backup '${db}_backup'
\set db_limit $db_limit

-- The name rule above came later than some apps. An ALTER ROLE below could
-- take the login away from another app or change its password, so stop
-- before the first change. An earlier version let the group of shop-app
-- become a login role, so a login role with members or with a database of
-- its own name is a group too.
DO \$guard\$
DECLARE taken text;
BEGIN
  SELECT string_agg(r.rolname, ', ') INTO taken FROM pg_roles r
    WHERE (r.rolname = '$db' AND r.rolcanlogin)
       OR (r.rolname IN ('${db}_owner', '${db}_app', '${db}_backup')
           AND (NOT r.rolcanlogin
                OR EXISTS (SELECT 1 FROM pg_auth_members m WHERE m.roleid = r.oid)
                OR EXISTS (SELECT 1 FROM pg_database d WHERE d.datname = r.rolname)));
  IF taken IS NOT NULL THEN
    RAISE EXCEPTION 'The role % exists with another purpose. $db must be a role that cannot log in. ${db}_owner, ${db}_app and ${db}_backup must be roles that can, with no members and no database of their own name. Another app may own it. If an interrupted run of an older version of this script left it, drop it and run again. Nothing was changed.', taken;
  END IF;
END
\$guard\$;

-- pg_hba.conf admits a role only to the database whose group role it is
-- in (samerole). The group holds no privilege and cannot log in.
SELECT format('CREATE ROLE %I NOLOGIN', :'db')
  WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'db') \gexec
-- LOGIN from the start, so a run that stops here does not trip the check above
-- next time. Without a password, nobody can log in yet.
SELECT format('CREATE ROLE %I LOGIN', r) FROM unnest(ARRAY[:'owner', :'app', :'backup']) AS r
  WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) \gexec
ALTER ROLE :"db" NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
ALTER ROLE :"owner" LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS
  CONNECTION LIMIT 5 PASSWORD :'owner_pw';
-- Row-level security binds this role, and it owns nothing, so it cannot turn it off.
ALTER ROLE :"app" LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT
  CONNECTION LIMIT :db_limit PASSWORD :'app_pw';
-- A stuck query or a forgotten transaction of one app holds locks and
-- connections on a server that every app shares. Never set these two on the
-- owner or backup role: they would kill long migrations and pg_dump.
ALTER ROLE :"app" SET statement_timeout = '$statement_timeout';
ALTER ROLE :"app" SET idle_in_transaction_session_timeout = '$idle_timeout';
-- pg_dump refuses a table with row-level security unless the role bypasses it.
-- The role can only read, because it holds SELECT and nothing else.
ALTER ROLE :"backup" LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION BYPASSRLS NOINHERIT
  CONNECTION LIMIT 4 PASSWORD :'backup_pw';
ALTER ROLE :"backup" SET default_transaction_read_only = on;
GRANT :"db" TO :"owner", :"app", :"backup" WITH INHERIT FALSE, SET FALSE;

SELECT format('CREATE DATABASE %I OWNER %I', :'db', :'owner')
  WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'db') \gexec
ALTER DATABASE :"db" OWNER TO :"owner";
-- One app cannot take every connection of the shared server.
ALTER DATABASE :"db" CONNECTION LIMIT :db_limit;
REVOKE ALL ON DATABASE :"db" FROM PUBLIC;
GRANT CONNECT ON DATABASE :"db" TO :"owner", :"app", :"backup";
-- A database made outside this script, or before this rule, may still let
-- PUBLIC connect. pg_hba.conf refuses those roles anyway.
SELECT format('REVOKE CONNECT, TEMPORARY ON DATABASE %I FROM PUBLIC', datname)
  FROM pg_database WHERE datallowconn \gexec

\connect :db
SET log_statement = 'none';
-- Objects that the owner makes later, in any schema.
ALTER DEFAULT PRIVILEGES FOR ROLE :"owner" GRANT USAGE ON SCHEMAS TO :"app", :"backup";
ALTER DEFAULT PRIVILEGES FOR ROLE :"owner" GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO :"app";
ALTER DEFAULT PRIVILEGES FOR ROLE :"owner" GRANT USAGE, SELECT ON SEQUENCES TO :"app";
ALTER DEFAULT PRIVILEGES FOR ROLE :"owner" GRANT SELECT ON TABLES TO :"backup";
ALTER DEFAULT PRIVILEGES FOR ROLE :"owner" GRANT SELECT ON SEQUENCES TO :"backup";
-- Objects that exist already: after a restore, or after a move from a
-- Postgres of the app's own.
SELECT format('GRANT USAGE ON SCHEMA %I TO %I, %I', nspname, :'app', :'backup'),
       format('GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA %I TO %I', nspname, :'app'),
       format('GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA %I TO %I', nspname, :'app'),
       format('GRANT SELECT ON ALL TABLES IN SCHEMA %I TO %I', nspname, :'backup'),
       format('GRANT SELECT ON ALL SEQUENCES IN SCHEMA %I TO %I', nspname, :'backup')
  FROM pg_namespace
  WHERE nspname NOT LIKE 'pg\_%' AND nspname <> 'information_schema' \gexec
SQL
} | docker exec -i -u postgres "$container" psql -X -q -v ON_ERROR_STOP=1 -d postgres

echo "Database $db is ready: ${db}_owner, ${db}_app and ${db}_backup can reach it, and no other database."
