# Restore production from a dump

Use this procedure when the app database is lost or damaged and you must put back a nightly dump.

The procedure restores into a new database first. It swaps the names only after the new copy matches its receipt. The damaged database stays on disk until you delete it.

WARNING: Visitors get a maintenance page from step 9 to step 13. Writes made after the dump are lost. Tell your users before you start.

## What you need

- A machine on the tailnet with admin access to the server.
- `docker`, `age`, `kamal` and the Infisical CLI on that machine.
- The app repo checked out, so that Kamal can read `config/deploy.yml`.
- These values for the app:

| Name | Example | Where it comes from |
|---|---|---|
| `APP` | `shop` | `service` in `config/deploy.yml` |
| `HOST` | `prod-1` | the accessory `host` |
| `DB` | `shop` | the app database name |
| `APP_ROLE` | `shop_app` | the role that owns the app tables |
| `PGSUPER` | `postgres` | `POSTGRES_USER` of the db accessory |

## Procedure

1. Set the values in your shell.

   ```sh
   APP=<app> HOST=<host> DB=<db> APP_ROLE=<role> PGSUPER=<superuser>
   export DOCKER_HOST="ssh://deploy@$HOST"
   ```

2. Read the age identity into memory from the project `<app>-drill`. Do not write it to a file.

   ```sh
   AGE_IDENTITY="$(infisical secrets get AGE_IDENTITY --projectId=<id of project <app>-drill> --env=prod --path=/ --plain)"
   ```

3. List the newest dumps with the time when R2 stored each one.

   ```sh
   docker exec "$APP-backup" sh -c 'rclone lsf --use-server-modtime --format tp --include "*.dump.age" "r2:$R2_BUCKET/$APP/"' | sort | tail -n 5
   ```

4. Pick the dump to restore. Its name must match its upload time within a few hours. If it does not, something other than `backup.sh` wrote it. Set `KEY` to its name without `.dump.age`.

   ```sh
   KEY=<stamp>
   ```

5. Create an empty database for the restore.

   ```sh
   docker exec "$APP-db" psql -U "$PGSUPER" -d postgres -c "CREATE DATABASE \"${DB}_restore\" OWNER \"$APP_ROLE\""
   ```

6. Stream the dump through your machine into the new database. The plaintext exists only in the pipe.

   ```sh
   docker exec "$APP-backup" sh -c "rclone cat \"r2:\$R2_BUCKET/$APP/$KEY.dump.age\"" \
     | age -d -i <(printf '%s\n' "$AGE_IDENTITY") \
     | docker exec -i "$APP-db" pg_restore -U "$PGSUPER" -d "${DB}_restore" \
         --no-owner --role="$APP_ROLE" --single-transaction
   ```

7. Compute a receipt of the new database. The migrations table and the receipt queries come from the backup container, so they match the app's settings and image.

   ```sh
   MSCHEMA="$(docker exec "$APP-backup" sh -c 'echo "${MIGRATIONS_SCHEMA:-public}"')"
   MTABLE="$(docker exec "$APP-backup" sh -c 'echo "${MIGRATIONS_TABLE:-schema_migrations}"')"
   MCOL="$(docker exec "$APP-backup" sh -c 'echo "${MIGRATIONS_COLUMN:-id}"')"
   docker exec "$APP-backup" sh -c 'cat /migration.sql; sed "/^.ir /d" /receipt.sql' \
     | docker exec -i "$APP-db" psql -U "$PGSUPER" -d "${DB}_restore" -XAt -v ON_ERROR_STOP=1 \
         -v mschema="$MSCHEMA" -v mtable="$MTABLE" -v mcol="$MCOL" -f - >restored.txt
   docker exec "$APP-backup" sh -c "rclone cat \"r2:\$R2_BUCKET/$APP/$KEY.receipt.txt\"" >expected.txt
   ```

8. Compare the receipts. The receipt was taken in the same snapshot as the dump, so they must match exactly.

   ```sh
   diff expected.txt restored.txt && echo "receipt matches"
   ```

   If they differ, or if the `migration=` line is empty, stop. Pick another dump and go back to step 4.

9. From the app repo, show the maintenance page and stop the app.

   ```sh
   kamal app maintenance
   kamal app stop
   ```

10. Swap the databases. The old database keeps its data under a new name.

    ```sh
    docker exec -i "$APP-db" psql -U "$PGSUPER" -d postgres -v ON_ERROR_STOP=1 <<SQL
    SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$DB' AND pid <> pg_backend_pid();
    ALTER DATABASE "$DB" RENAME TO "${DB}_old_$(date -u +%Y%m%d)";
    ALTER DATABASE "${DB}_restore" RENAME TO "$DB";
    SQL
    ```

11. Apply the database-level grants again. `pg_dump` does not save `GRANT CONNECT` or `ALTER ROLE ... IN DATABASE` settings. For example, give the backup role `CONNECT` on `$DB` again.

12. Start the app and end maintenance.

    ```sh
    kamal app boot
    kamal app live
    ```

13. Run the `release-check` skill. The app must answer 200 on `/up`.

14. Take a fresh backup now, so that the next drill tests the restored data.

    ```sh
    docker exec "$APP-backup" /backup.sh
    ```

15. After 7 days without problems, delete the old database.

    ```sh
    docker exec "$APP-db" psql -U "$PGSUPER" -d postgres -c "DROP DATABASE \"${DB}_old_<date>\""
    ```

## If the whole server is gone

Replace the server first with [host-replacement.md](host-replacement.md). Boot the db accessory. Then start this procedure at step 1.

A Hetzner whole-disk backup is the second layer. It restores the full server to its last snapshot. Use it when the R2 dumps are not available.
