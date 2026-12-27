#!/usr/bin/env bash
# Tests scripts/rollback-guard.sh against crafted git histories. In every
# history a destructive migration lands after TARGET.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GUARD="$ROOT/scripts/rollback-guard.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok - $*"; }

# repo NAME: a repo with one harmless migration. TARGET is its first commit.
repo() {
  cd "$WORK" && rm -rf "$1" && mkdir -p "$1/db/migrations" && cd "$1"
  git init -q -b main
  for i in 1 2 3 4 5 6; do echo "ALTER TABLE users ADD COLUMN c$i text;" >>db/migrations/0001_init.sql; done
  commit init
  TARGET="$(git rev-parse HEAD)"
}
commit() { git add -A && git -c user.name=t -c user.email=t@example.com commit -qm "$1"; }
add() { mkdir -p "$(dirname "$1")" && printf '%s\n' "$2" >"$1"; }
guard() { TARGET="$TARGET" MIGRATIONS_DIR="${DIR:-db/migrations}" "$@" bash "$GUARD" >"$WORK/out" 2>&1; }
refused() { if guard "$@"; then fail "$NAME: allowed. $(cat "$WORK/out")"; fi; }
allowed() { guard "$@" || fail "$NAME: refused. $(cat "$WORK/out")"; }

NAME="a DROP with no contract marker"
repo drop; add db/migrations/0002_drop.sql 'ALTER TABLE users DROP COLUMN c1;'; commit drop
refused env
pass "refuses $NAME"

NAME="a marker in another case and a split statement"
repo marker; add db/migrations/0002_x.sql "$(printf -- '-- Contract: c2\nALTER TABLE users\n  ALTER COLUMN c2\n  TYPE integer USING 0;')"; commit x
refused env
pass "refuses $NAME"

NAME="a contract squashed away before HEAD"
repo squash; add db/migrations/0002_drop.sql 'DROP TABLE legacy;'; commit contract
git rm -q -r db/migrations; add db/migrations/0000_baseline.sql 'CREATE TABLE users (id int);'; commit squash
refused env
pass "refuses $NAME"

NAME="an old migration renamed and edited into a contract"
repo rename; git mv db/migrations/0001_init.sql db/migrations/0001_init_and_drop.sql
echo 'ALTER TABLE users RENAME COLUMN c1 TO c9;' >>db/migrations/0001_init_and_drop.sql; commit rename
refused env
pass "refuses $NAME"

NAME="a migrations path that does not exist at HEAD"
repo missing; add services/api/db/migrations/0002_drop.sql 'DROP TABLE legacy;'; commit drop
DIR=db/migration refused env
DIR=db/migrations refused env APP_DIR=services/web
pass "refuses $NAME"

NAME="a contract that the live database applied, even with the override"
repo applied; add db/migrations/0002_drop.sql 'DROP TABLE legacy;'; commit drop
refused env LIVE_MIGRATION=2 CONFIRM_UNAPPLIED=true
grep -q 'Fix forward' "$WORK/out" || fail "$NAME: wrong reason. $(cat "$WORK/out")"
pass "refuses $NAME"

NAME="a contract that the live database never applied"
repo unapplied; add db/migrations/0002_expand.sql 'ALTER TABLE users ADD COLUMN c7 text;'; commit expand
add db/migrations/0003_drop.sql 'ALTER TABLE users DROP COLUMN c1;'; commit contract
allowed env LIVE_MIGRATION=2
refused env
allowed env CONFIRM_UNAPPLIED=true
pass "allows $NAME, and needs the override when the live version is unknown"

NAME="harmless migrations in a monorepo app folder"
repo mono; mkdir -p services/api && git mv db services/api/db; commit move
TARGET="$(git rev-parse HEAD)"
add services/api/db/migrations/0002_add.sql 'CREATE INDEX users_c1 ON users (c1);'; commit add
DIR=db/migrations allowed env APP_DIR=services/api
pass "allows $NAME"

# matches TEXT [FILE]: a new migration with TEXT alone must be reported.
matches() {
  local file="${2:-db/migrations/0002_x.sql}"
  NAME="$1"
  repo pattern; add "$file" "$1"; commit x
  refused env
  grep -qF "$file at " "$WORK/out" || fail "$NAME: wrong reason. $(cat "$WORK/out")"
  pass "refuses $NAME"
}
matches 'ALTER TABLE users ALTER COLUMN c1 SET NOT NULL;'
matches 'ALTER TABLE users ADD CONSTRAINT c1_len CHECK (length(c1) < 9);'
matches 'ALTER TABLE users ADD FOREIGN KEY (c1) REFERENCES teams (id);'
matches 'CREATE UNIQUE INDEX users_c1 ON users (c1);'
matches "$(printf 'ALTER TABLE users\n  ADD COLUMN c7 text\n  NOT NULL;')"
matches 'ALTER TABLE users ADD c7 text NOT NULL;'
matches 'add_check_constraint :users, "c1 > 0"' db/migrations/0002_x.rb
matches 'add_foreign_key :users, :teams' db/migrations/0002_x.rb
matches 'add_unique_constraint :users, :c1' db/migrations/0002_x.rb
matches 'change_column_null :users, :c1, false' db/migrations/0002_x.rb
matches 'add_column :users, :c7, :string, null: false' db/migrations/0002_x.rb
matches 'add_index :users, :c1, unique: true' db/migrations/0002_x.rb
matches 'op.create_index("users_c1", "users", ["c1"], unique=True)' db/migrations/0002_x.py
matches 'op.create_foreign_key("fk", "users", "teams", ["c1"], ["id"])' db/migrations/0002_x.py
matches 'op.alter_column("users", "c1", nullable=False)' db/migrations/0002_x.py
# Postgres checks each of these on an insert that leaves the new column out.
matches 'ALTER TABLE users ADD COLUMN c7 int CHECK (id > 0);'
matches 'ALTER TABLE users ADD COLUMN account int DEFAULT 0 REFERENCES accounts(id);'
# shellcheck disable=SC2016 # $$ is a Postgres quote
matches 'ALTER TABLE ONLY public.users ADD COLUMN IF NOT EXISTS c7 text DEFAULT $$x$$ UNIQUE;'
matches 'ALTER TABLE "users" ADD COLUMN c7 bigserial PRIMARY KEY;'
matches 'ALTER TABLE users ADD COLUMN c7 int4range DEFAULT int4range(0, 9), ADD EXCLUDE USING gist (c7 WITH &&);'
matches 'ALTER TABLE users ADD COLUMN c7 int GENERATED ALWAYS AS (1 / id) STORED;'
matches "DO \$\$ BEGIN EXECUTE 'ALTER TABLE users ADD COLUMN c7 int CHECK (id > 0)'; END \$\$;"
matches 'execute "ALTER TABLE users ADD COLUMN c7 int CHECK (id > 0)"' db/migrations/0002_x.rb
matches "$(printf 'execute <<~SQL\n  ALTER TABLE users\n    ADD COLUMN c7 int UNIQUE\nSQL')" db/migrations/0002_x.rb
matches "$(printf 'op.execute("ALTER TABLE users "\n           "ADD COLUMN c7 int CHECK (id > 0)")')" db/migrations/0002_x.py
matches 'op.create_primary_key("pk", "users", ["c1"])' db/migrations/0002_x.py
matches 'op.create_exclude_constraint("ex", "users", ("c1", "="))' db/migrations/0002_x.py
matches 'op.add_column("users", sa.Column("c7", sa.Integer(), sa.ForeignKey("teams.id"), server_default="0"))' db/migrations/0002_x.py
matches 'op.add_column("users", sa.Column("c7", sa.String(), server_default="("), nullable=False)' db/migrations/0002_x.py
matches "$(printf 'add_column :users, :c7, :string,\n  null: false')" db/migrations/0002_x.rb
matches 'add_reference :users, :team, foreign_key: true, default: 0' db/migrations/0002_x.rb
matches 'add_timestamps :users' db/migrations/0002_x.rb
# A name in a comment, in a string or in another schema does not make users new.
matches "$(printf -- '-- CREATE TABLE users (id int);\nALTER TABLE users ADD COLUMN c7 int CHECK (id > 0);')"
matches "INSERT INTO log VALUES ('create table users (id int)'); ALTER TABLE users ADD COLUMN c7 int UNIQUE;"
matches "$(printf '\"\"\"create table users\"\"\"\nop.create_unique_constraint(\"u\", \"users\", [\"c1\"])')" db/migrations/0002_x.py
matches 'CREATE TABLE audit.users (id int); CREATE UNIQUE INDEX u ON users (c1);'
matches 'CREATE TABLE IF NOT EXISTS users (id int); CREATE UNIQUE INDEX u ON users (c1);'
matches "$(printf 'create_table :tags do |t|\n  t.string :name, null: false\nend\nadd_column :users, :c7, :string, null: false')" db/migrations/0002_x.rb
matches "$(printf 'op.create_table("tags", sa.Column("id", sa.Integer(), nullable=False))\nop.add_column("users", sa.Column("c7", sa.Integer(), nullable=False))')" db/migrations/0002_x.py
matches 'op.create_table("tags", sa.Column("id", sa.Integer()), schema="x"); op.create_unique_constraint("u", "tags", ["id"])' db/migrations/0002_x.py

# Strings, quoted names and comments can hide where a statement ends or which
# table is new. Seen on Postgres 18.7: each of these runs, and then a write of the
# old code to users fails, on the new rule or on the new type.
matches "ALTER TABLE users ADD COLUMN c text DEFAULT \$\$;\$\$ CHECK(id > 0);"
matches "ALTER TABLE users ADD COLUMN c text DEFAULT \$x\$;\$\$;\$x\$ CHECK (id > 0);"
matches "ALTER TABLE users ADD COLUMN c text DEFAULT E'\\';' CHECK (id > 0);"
matches "ALTER TABLE users ADD COLUMN c text DEFAULT ''';' CHECK (id > 0);"
matches 'ALTER TABLE users ALTER COLUMN c1 SET /* note */ NOT NULL;'
matches 'ALTER TABLE users ALTER COLUMN c1 /* note */ TYPE integer USING 0;'
matches "COMMENT ON TABLE users IS \$\$CREATE TABLE users (id int)\$\$; ALTER TABLE users ADD c int NOT NULL;"
matches "CREATE FUNCTION f() RETURNS void LANGUAGE sql AS \$\$ CREATE TABLE users (id int) \$\$; ALTER TABLE users ADD c int NOT NULL;"
matches '/* a /* CREATE TABLE x (id int); */ CREATE TABLE users (id int); */ ALTER TABLE users ADD c int NOT NULL;'
matches 'ALTER TABLE users ADD COLUMN "a;b" int NOT NULL;'
matches "$(printf 'ALTER TABLE users -- a;b\n  ADD c int NOT NULL;')"
matches "$(printf "DO \$\$ BEGIN EXECUTE 'ALTER TABLE users '\n  'ADD c int NOT NULL'; END \$\$;")"
# These three have no inline rule after ALTER TABLE, so no other search sees them.
matches "DO \$\$ BEGIN EXECUTE format('ALTER TABLE users ADD CONSTRAINT %I %s', 'k', d); END \$\$;"
matches "ALTER DOMAIN email ADD CHECK (VALUE <> 'x');"
matches 'ALTER DOMAIN email SET NOT NULL;'
# psql takes the rows of COPY as data, so a quote in one opens no string.
matches "$(printf "COPY log FROM stdin;\nit's\n\\\\.\nALTER TABLE users ADD c int NOT NULL;\nINSERT INTO log VALUES ('x');")"
# After a change of the search path, a bare name can be a table in any schema.
matches "$(printf 'CREATE SCHEMA audit;\nSET search_path = audit, public;\nCREATE TABLE users(id int);\nALTER TABLE public.users ALTER c1 SET NOT NULL;')"
matches "CREATE SCHEMA audit; SELECT set_config('search_path', 'audit', false); CREATE TABLE users(id int); ALTER TABLE public.users ALTER c1 SET NOT NULL;"
matches "CREATE SCHEMA audit; SET LOCAL SCHEMA 'audit'; CREATE TABLE users(id int); CREATE UNIQUE INDEX u ON public.users (c1);"
matches 'CREATE TABLE audit.users(id int); ALTER TABLE public.users ALTER c1 SET NOT NULL;'
matches "$(printf 'connection.schema_search_path = "audit"\ncreate_table :users\nexecute "ALTER TABLE public.users ALTER c1 SET NOT NULL"')" db/migrations/0002_x.rb
matches "$(printf "COPY log FROM stdin;\n\"some\n\\\\.\nALTER TABLE users ADD c int NOT NULL;\nINSERT INTO log VALUES ('some\"');")"
matches "$(printf 'COPY public.log (v) FROM stdin WITH (FORMAT text);\nCREATE TABLE users (id int);\n\\.\nALTER TABLE users ADD c int NOT NULL;')"
# psql runs the rest of the COPY line after the rows.
matches "$(printf 'COPY log FROM stdin; ALTER TABLE users ADD c int NOT NULL;\nx\n\\.')"
# A string that goes on after a line break keeps its kind.
matches "$(printf "ALTER TABLE users ADD c text DEFAULT E'abc'\n'\\\\';' CHECK (id > 0);")"
matches "$(printf "ALTER TABLE users ADD c text DEFAULT E'abc' -- note\n  '\\\\';' CHECK (id > 0);")"
matches "$(printf "ALTER TABLE users ADD c text DEFAULT 'abc'\n'\\\\' CHECK (id > 0);")"
# These run the string.
matches "SELECT run_everywhere('ALTER TABLE users ADD c int NOT NULL');"
matches "$(printf "SELECT 'ALTER TABLE users ADD c int NOT NULL' \\\\gexec")"
matches "$(printf "SELECT 'ALTER TABLE users ADD c int NOT NULL';\n\\\\gexec")"
matches "$(printf "VALUES ('ALTER TABLE users ADD c int NOT NULL') \\\\gexec")"
matches "$(printf "VALUES ('ALTER TABLE users ADD c int NOT NULL') \\\\gset")"
matches "VALUES (run_everywhere('ALTER TABLE users ADD c int NOT NULL'));"
matches "execute \"VALUES ('ALTER TABLE users ADD c int NOT NULL')\"" db/migrations/0002_x.rb
matches "DO \$\$ DECLARE q text; BEGIN SELECT 'ALTER TABLE users ADD c int NOT NULL' INTO q; EXECUTE q; END \$\$;"
# The old code writes to the parent, and Postgres sends the row to the partition.
matches 'CREATE TABLE users_new PARTITION OF users FOR VALUES FROM (1) TO (10); ALTER TABLE users_new ALTER c1 SET NOT NULL;'
matches 'ALTER TABLE users ADD COLUMN c7 int GENERATED BY DEFAULT AS IDENTITY;'
# Prose, not a statement.
matches "$(printf '"""Create table users as in the design."""\nop.create_unique_constraint("u", "users", ["c1"])')" db/migrations/0002_x.py
matches 'execute "ALTER TABLE users ALTER c1 SET NOT NULL"' db/migrations/0002_x.rb
matches 'db.Exec("ALTER TABLE users ADD c int\nNOT NULL")' db/migrations/0002_x.go
# A language that the guard does not know.
matches 'sqlx::query("ALTER TABLE users ALTER c1 SET NOT NULL");' db/migrations/0002_x.rs
matches 'sqlx::query("ALTER TABLE users ADD c int NOT NULL");' db/migrations/0002_x.rs

# harmless TEXT [FILE]: a new migration with TEXT alone must pass.
harmless() {
  NAME="$1"
  repo harmless; add "${2:-db/migrations/0002_x.sql}" "$1"; commit x
  allowed env
  pass "allows $NAME"
}
harmless 'op.create_table("other", sa.Column("id", sa.Integer(), nullable=False), sa.Column("n", sa.String(), unique=True), sa.PrimaryKeyConstraint("id"))' db/migrations/0002_x.py
harmless "$(printf 'op.create_table("tags", sa.Column("id", sa.Integer(), sa.ForeignKey("a.id"), nullable=False))\nop.create_index(op.f("ix"), "tags", ["id"], unique=True)\nop.create_foreign_key(None, "tags", "users", ["id"], ["id"])')" db/migrations/0002_x.py
harmless "$(printf 'add_column :users, :c7, :string\ncreate_table :tags do |t|\n  t.string :name, null: false, index: { unique: true }\n  t.timestamps\nend\nadd_index :tags, :name, unique: true\nadd_foreign_key :tags, :users')" db/migrations/0002_x.rb
harmless 'add_column :users, :c7, :string, null: true # not null: false' db/migrations/0002_x.rb
harmless 'add_index :users, :c1, unique: false' db/migrations/0002_x.rb
harmless 'op.add_column("users", sa.Column("c7", sa.Integer(), nullable=True))' db/migrations/0002_x.py
harmless "$(printf 'execute "ALTER TABLE users ADD COLUMN c7 text"\ncreate_table(:tags) { |t| t.references :user, null: false }')" db/migrations/0002_x.rb
harmless "$(printf 'CREATE TABLE \"Tags\" (id bigint NOT NULL);\nCREATE UNIQUE INDEX t ON \"Tags\" (id);\nALTER TABLE \"Tags\" ADD CONSTRAINT f FOREIGN KEY (id) REFERENCES users (id);')"
harmless "ALTER TABLE users ADD COLUMN \"check\" text DEFAULT 'not null';"
harmless 'CREATE TABLE tags(id int); ALTER TABLE tags ALTER COLUMN id SET NOT NULL;'
harmless "INSERT INTO log VALUES ('ALTER TABLE users ADD COLUMN c int NOT NULL');"
harmless "CREATE TABLE \"a;b\" (id int); DO \$\$ BEGIN ALTER TABLE \"a;b\" ADD CONSTRAINT k CHECK (id > 0); EXCEPTION WHEN duplicate_object THEN null; END \$\$;"
harmless '/* a /* b */ ALTER TABLE users ADD c int NOT NULL; */ SELECT 1;'
harmless 'CREATE TABLE audit.users(id int); ALTER TABLE audit.users ALTER id SET NOT NULL;'
harmless 'CREATE TABLE tags(id int); ALTER TABLE public.tags ALTER id SET NOT NULL;'
harmless "$(printf 'COPY log FROM stdin;\nALTER TABLE users ALTER c1 SET NOT NULL;\n\\.')"
harmless 'CREATE TABLE tags AS SELECT id FROM users; ALTER TABLE tags ALTER id SET NOT NULL;'
harmless 'CREATE TABLE tags AS WITH u AS (SELECT id FROM users) SELECT id FROM u; CREATE UNIQUE INDEX i ON tags(id);'
harmless 'CREATE TABLE tags(id int) PARTITION BY RANGE (id); CREATE TABLE tags0 PARTITION OF tags FOR VALUES FROM (1) TO (10); ALTER TABLE tags0 ALTER id SET NOT NULL;'
harmless "SELECT 'ALTER TABLE users ADD COLUMN c int NOT NULL';"
harmless "VALUES ('ALTER TABLE users ADD COLUMN c int NOT NULL');"
harmless "WITH batch(v) AS (VALUES ('ALTER TABLE users ADD c int NOT NULL')) INSERT INTO log SELECT v FROM batch;"
harmless 'ALTER TABLE users ADD COLUMN generated boolean;'
# A known limit, allowed on purpose. Once tags holds a row of a user, the old
# code cannot delete that user or change its id, because the key has no action.
harmless 'CREATE TABLE tags (user_id int REFERENCES users (id)); ALTER TABLE tags ADD FOREIGN KEY (user_id) REFERENCES users (id);'

NAME="a new table with NOT NULL columns, next to a nullable new column"
repo create; add db/migrations/0002_teams.sql "$(printf -- '-- Add the teams table\nCREATE TABLE teams (\n  id bigint NOT NULL,\n  name text NOT NULL\n);')"; commit create
allowed env
add db/migrations/0003_both.sql "$(printf 'ALTER TABLE users ADD COLUMN c7 text;\nCREATE TABLE tags (id bigint NOT NULL);')"; commit both
allowed env
pass "allows $NAME"

NAME="a migrations path outside the repo, also through a symlink"
repo outside; mkdir -p "$WORK/elsewhere"; ln -s "$WORK/elsewhere" link; add db/migrations/0002_x.sql 'SELECT 1;'; commit x
for dir in ../elsewhere link . db/../..; do
  DIR="$dir" refused env
  grep -q 'is outside the repo' "$WORK/out" || fail "$NAME: wrong reason for $dir. $(cat "$WORK/out")"
done
DIR=db/../db//migrations/ allowed env
pass "refuses $NAME"

NAME="an applied contract with the same text as a newer one that never ran"
repo twin; add db/migrations/0002_drop.sql 'DROP TABLE legacy;'; commit drop
add db/migrations/0003_drop_again.sql 'DROP TABLE legacy;'; commit again
refused env LIVE_MIGRATION=2
grep -q '0002_drop.sql' "$WORK/out" || fail "$NAME: wrong reason. $(cat "$WORK/out")"
pass "refuses $NAME"

NAME="a history that git cannot list"
repo broken; add db/migrations/0002_add.sql 'CREATE INDEX users_c1 ON users (c1);'; commit add
allowed env
mkdir -p "$WORK/gitshim"
for sub in rev-list diff-tree; do
  # shellcheck disable=SC2016 # the shim expands $1 and $@, not this script
  printf '#!/bin/sh\n[ "$1" = %s ] && exit 1\nexec "%s" "$@"\n' "$sub" "$(command -v git)" >"$WORK/gitshim/git"
  chmod 0755 "$WORK/gitshim/git"
  refused env PATH="$WORK/gitshim:$PATH"
  grep -q 'Cannot list' "$WORK/out" || fail "$NAME: wrong reason with a failing $sub. $(cat "$WORK/out")"
done
pass "refuses $NAME"

NAME="a DROP in a migration whose file name git would quote"
for file in '0002_é.sql' '0002 "quoted" name.sql'; do
  repo quoted; add "db/migrations/$file" 'DROP TABLE users;'; commit drop
  refused env
  grep -q '0002' "$WORK/out" || fail "$NAME: wrong reason for $file. $(cat "$WORK/out")"
done
pass "refuses $NAME"

echo "all rollback-guard tests passed"
