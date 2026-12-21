-- The newest applied migration. An empty table prints an empty value.
-- mschema, mtable and mcol are psql variables set by the calling script.
\if :{?mschema}
\else
\set mschema public
\endif
SELECT 'migration=' || coalesce(max(:"mcol")::text, '') FROM :"mschema".:"mtable";
