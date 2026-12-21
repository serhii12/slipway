-- Runs once, when the data directory is new. No role but the superuser
-- may connect to these databases. scripts/app-database.sh does the same
-- for each app database.
REVOKE CONNECT, TEMPORARY ON DATABASE postgres FROM PUBLIC;
REVOKE CONNECT, TEMPORARY ON DATABASE template1 FROM PUBLIC;
