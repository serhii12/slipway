#!/usr/bin/env bash
# Usage: app-database.sh [--container NAME] [--connection-limit N] APP
#
# Creates or updates the database and the roles of one app on the shared
# Postgres of a server. Every statement checks first, so a second run
# changes only the passwords. Run it from a machine on the tailnet, with the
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
# The SQL goes to `docker exec -u postgres <container> psql` on stdin, over
# the socket inside the container. No password is in a command line or in
# OpenTofu state, and Postgres needs no superuser login over the network.
set -euo pipefail

usage() { sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-2}"; }

container=platform-db
db_limit=30
args=()
while [ $# -gt 0 ]; do
  case "$1" in
    --container) container="${2:?--container needs a name}"; shift ;;
    --connection-limit) db_limit="${2:?--connection-limit needs a number}"; shift ;;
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
db="${app//-/_}"
case "$db" in
  postgres|template0|template1|pg_*) die "$db is a name that Postgres reserves." ;;
esac
[[ "$db_limit" =~ ^[1-9][0-9]{0,3}$ ]] || die "--connection-limit must be a number from 1 to 9999."
[[ "$container" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || die "--container must be a container name."

# parse NAME ROLE: checks the URL in $NAME and prints its password.
host_port=""
parse() {
  local name="$1" role="$2" url="${!1:-}"
  [ -n "$url" ] || die "$name is empty. Run this under infisical run for the project of $app."
  local re='^postgres(ql)?://([a-z0-9_]+):([A-Za-z0-9._~-]+)@([A-Za-z0-9.-]+)(:[0-9]+)?/([a-z0-9_]+)\?(.*)$'
  [[ "$url" =~ $re ]] || die "$name is not postgres://<role>:<password>@<host>:<port>/<db>?sslmode=require with the allowed password characters."
  local user="${BASH_REMATCH[2]}" pass="${BASH_REMATCH[3]}" hp="${BASH_REMATCH[4]}${BASH_REMATCH[5]}" dbname="${BASH_REMATCH[6]}" query="${BASH_REMATCH[7]}"
  [ "$user" = "$role" ] || die "$name logs in as $user. It must log in as $role."
  [ "$dbname" = "$db" ] || die "$name names the database $dbname. It must name $db."
  [[ "&$query&" =~ \&sslmode=(require|verify-ca|verify-full)\& ]] || die "$name has no sslmode=require. The server refuses connections without TLS."
  [ "${#pass}" -ge 24 ] || die "The password in $name is shorter than 24 characters."
  if [ -z "$host_port" ]; then
    host_port="$hp"
  elif [ "$host_port" != "$hp" ]; then
    die "$name names $hp, but another URL names $host_port. All three must name the same server."
  fi
  printf '%s' "$pass"
}
owner_pw="$(parse MIGRATE_DATABASE_URL "${db}_owner")"
app_pw="$(parse DATABASE_URL "${db}_app")"
backup_pw="$(parse BACKUP_DATABASE_URL "${db}_backup")"
[ "$owner_pw" != "$app_pw" ] && [ "$owner_pw" != "$backup_pw" ] && [ "$app_pw" != "$backup_pw" ] \
  || die "The three roles must have three different passwords."

echo "Setting up database $db and its roles in $container${DOCKER_HOST:+ on $DOCKER_HOST}"

# Every value was checked above against a character set that needs no
# quoting, so the \set lines below cannot break out of their quotes.
docker exec -i -u postgres "$container" psql -X -q -v ON_ERROR_STOP=1 -d postgres <<SQL
-- A slow CREATE ROLE must not write its password to the log.
SET log_statement = 'none';
SET log_min_duration_statement = -1;
-- A second run grants memberships that exist already. That is not news.
SET client_min_messages = warning;
\set db '$db'
\set owner '${db}_owner'
\set app '${db}_app'
\set backup '${db}_backup'
\set owner_pw '$owner_pw'
\set app_pw '$app_pw'
\set backup_pw '$backup_pw'
\set db_limit $db_limit

-- pg_hba.conf admits a role only to the database whose group role it is
-- in (samerole). The group holds no privilege and cannot log in.
SELECT format('CREATE ROLE %I NOLOGIN', :'db')
  WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'db') \gexec
SELECT format('CREATE ROLE %I', r) FROM unnest(ARRAY[:'owner', :'app', :'backup']) AS r
  WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) \gexec
ALTER ROLE :"db" NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
ALTER ROLE :"owner" LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS
  CONNECTION LIMIT 5 PASSWORD :'owner_pw';
-- Row-level security binds this role, and it owns nothing, so it cannot turn it off.
ALTER ROLE :"app" LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT
  CONNECTION LIMIT :db_limit PASSWORD :'app_pw';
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

echo "Database $db is ready: ${db}_owner, ${db}_app and ${db}_backup can reach it, and no other database."
