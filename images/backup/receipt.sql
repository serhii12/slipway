-- The newest migration, then an exact row count per table.
\ir migration.sql
-- COLLATE "C", so the line order never depends on the database locale.
SELECT format('select %L || ''='' || count(*) from %I.%I',
              schemaname || '.' || relname, schemaname, relname)
FROM pg_stat_user_tables ORDER BY (schemaname || '.' || relname) COLLATE "C" \gexec
