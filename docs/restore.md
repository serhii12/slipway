# Restore production from a dump

Use this procedure when an app database is lost or damaged and you must put back a nightly dump. For the database of a self-hosted Infisical, use [self-hosted-infisical.md](self-hosted-infisical.md#restore-infisical).

The app database is on the server's shared Postgres, `platform-db`, next to the databases of other apps. The procedure touches only this app's database. It restores into a new database first. It swaps the names only after the new copy matches its receipt. A damaged database stays on disk until you delete it. A database that is missing needs no swap, and step 11 has its own command for that.

Slipway's nightly R2 dumps cover only the Postgres database of each app. They do not cover app Docker volumes or files outside Postgres. Separate from R2, each Hetzner server has whole-disk backups turned on (`backups = true` in `infra/modules/hetzner-server/main.tf`). See [If the R2 dumps are gone too](#if-the-r2-dumps-are-gone-too). No step here has run on a real account yet.

WARNING: Visitors get a maintenance page with status 503 from step 10 to step 13. Writes made after the dump are lost. Tell your users before you start.

## What you need

- A machine on the tailnet with admin access to the server.
- `docker`, `age`, `kamal`, `gh` and the Infisical CLI on that machine. `age` must be as new as the `age-keygen` that made the app's key. age 1.4.0 makes post-quantum keys by default, and age 1.1.1 cannot read them.
- The app repo checked out, so that Kamal can read `config/deploy.yml`. Below, `<app checkout>` is the folder that holds `config/`.
- A Slipway checkout at the commit that the app pins, for `scripts/app-database.sh`. Below, it is `<slipway checkout>`.
- These values for the app:

| Name | Example | Where it comes from |
|---|---|---|
| `APP` | `shop-api` | `service` in `config/deploy.yml` |
| `HOST` | `prod-1` | the backup accessory `host` |
| `DB` | `shop_api` | `APP` with dashes changed to underscores |
| `OWNER` | `shop_api_owner` | `DB` followed by `_owner` |

Every `psql` and `pg_restore` below runs inside `platform-db` as the OS user `postgres`. The server admits that user on the container's socket only.

## Procedure

1. Set the values in your shell.

   ```sh
   APP=<app> HOST=<host> DB=<db> OWNER=<db>_owner
   export DOCKER_HOST="ssh://deploy@$HOST"
   ```

2. Read the age identity into memory from the project `<app>-drill`. Do not write it to a file.

   ```sh
   AGE_IDENTITY="$(infisical secrets get AGE_IDENTITY --projectId=<id of project <app>-drill> --env=prod --path=/ --plain)"
   ```

   If Infisical is down, use your offline copy of `AGE_IDENTITY` from your password manager for steps 3 to 8. That lets you decrypt the dump, restore into `${DB}_restore` and check the receipt. A full restore still needs the other app credentials from Infisical for steps 12 and 13. Confirm Infisical is back before you enter maintenance in step 10 or swap the database in step 11.

3. List the newest dumps with the time when R2 stored each one.

   ```sh
   docker exec "$APP-backup" sh -c 'rclone lsf --use-server-modtime --format tp --include "*.dump.age" "r2:$R2_BUCKET/$APP/"' | sort | tail -n 5
   ```

4. Pick the dump to restore. Its name must match its upload time within a few hours. If it does not, something other than `backup.sh` wrote it. Set `KEY` to its name without `.dump.age`.

   ```sh
   KEY=<stamp>
   ```

5. Create an empty database for the restore. No group role has its name, so `pg_hba.conf` lets no app role connect to it. If Postgres says that the owner role does not exist, the roles are gone too. Run step 12 first. It makes the roles and an empty database.

   ```sh
   docker exec -u postgres platform-db psql -X -d postgres -c "CREATE DATABASE \"${DB}_restore\" OWNER \"$OWNER\""
   ```

6. Stream the dump through your machine into the new database. The plaintext exists only in the pipe. `--role` makes the owner role own every restored object.

   ```sh
   docker exec "$APP-backup" sh -c "rclone cat \"r2:\$R2_BUCKET/$APP/$KEY.dump.age\"" \
     | age -d -i <(printf '%s\n' "$AGE_IDENTITY") \
     | docker exec -i -u postgres platform-db pg_restore -d "${DB}_restore" \
         --no-owner --role="$OWNER" --exit-on-error
   ```

   The restore stops at the first error. If it stops, drop `"${DB}_restore"` and start again at step 5. The drill restores with the same flag.

7. Compute a receipt of the new database. The migrations table and the receipt queries come from the backup container, so they match the app's settings and image.

   ```sh
   MSCHEMA="$(docker exec "$APP-backup" sh -c 'echo "${MIGRATIONS_SCHEMA:-public}"')"
   MTABLE="$(docker exec "$APP-backup" sh -c 'echo "${MIGRATIONS_TABLE:-schema_migrations}"')"
   MCOL="$(docker exec "$APP-backup" sh -c 'echo "${MIGRATIONS_COLUMN:-id}"')"
   docker exec "$APP-backup" sh -c 'cat /migration.sql; sed "/^.ir /d" /receipt.sql' \
     | docker exec -i -u postgres platform-db psql -d "${DB}_restore" -XAt -v ON_ERROR_STOP=1 \
         -v mschema="$MSCHEMA" -v mtable="$MTABLE" -v mcol="$MCOL" -f - >restored.txt
   docker exec "$APP-backup" sh -c "rclone cat \"r2:\$R2_BUCKET/$APP/$KEY.receipt.txt\"" >expected.txt
   ```

8. Compare the receipts. The receipt was taken in the same snapshot as the dump, so they must match exactly.

   ```sh
   grep '^migration=.' expected.txt && diff expected.txt restored.txt && echo "receipt matches"
   ```

   If you do not see "receipt matches", stop. Two empty files are no match: then a command in step 6 or 7 failed. Drop `${DB}_restore`, pick another dump and go back to step 4.

9. Hold new deploys and collect two facts. The app itself does not change yet.

   1. Stop and ask the owner before you hold deploys. In the service repo, write down the Actions settings, then turn GitHub Actions off. This stops every workflow of the repo, `ci` too.

      ```sh
      gh api repos/<owner>/<service-repo>/actions/permissions
      gh api -X PUT repos/<owner>/<service-repo>/actions/permissions -F enabled=false
      gh run list --repo <owner>/<service-repo> --limit 10
      ```

      If a `deploy` or `rollback` run is queued or in progress, wait until it ends. Do not cancel it, because a half-finished run can leave the Kamal lock held. If you stop before step 13, turn Actions on again as in step 13.

   2. Check whether the original database still exists.

      ```sh
      docker exec -u postgres platform-db psql -X -At -d postgres -c "SELECT count(*) FROM pg_database WHERE datname = '$DB'"
      ```

      `1` means that it exists. `0` means that it is missing. Step 11 needs the answer.

   3. Read the live SHA from the server. A failed run can still have installed a newer image, so the newest successful run does not prove what is live.

      ```sh
      docker ps -a --filter "label=service=$APP" --filter label=role \
        --format '{{.CreatedAt}}  {{.State}}  {{.Label "role"}}  {{.Image}}  {{.Label "org.opencontainers.image.revision"}}'
      ```

      The newest container is on top. For each role, take the newest one that is `running` or `restarting`. Only if there is none, take the newest one of all. A newer container that is stopped comes from a deploy that failed to boot. The tag of the image and the last column both name the commit. An image ID in place of a tag means that the tag moved. Then use the last column.

   4. Compare that SHA with the newest runs, the failed ones too. Do not use the commit that the run list shows. It can be another one.

      ```sh
      cd <app checkout>
      gh run list --all --workflow deploy.yml --limit 5
      gh run list --all --workflow rollback.yml --limit 5
      gh run view <run id> --log | grep -oE '(Live( after rollback)?:|never served) [0-9a-f]{40}'
      ```

      Kamal finished in each run that prints such a line, also in a run that says `never served`. The newest of them must name the SHA from the server. A run that was skipped, or that failed before Kamal finished, prints none. If the app still answers, `sha` in `https://<app host>/version.json` must be the same too.

   5. Write down the live SHA. Stop and ask the owner if no container is left, if two roles or two columns name different commits, if no run names a SHA, or if the server and the runs disagree. Do not guess. An older commit can break on the data. If you stop here, turn Actions on again as in step 13.

10. Confirm Infisical is back before you start this step, because steps 12 and 13 need it. Stop and ask the owner before this step. Ask for steps 10 to 13 together, the deploy too. The app is down until step 13. Show the maintenance page and stop the app container.

    ```sh
    cd <app checkout>
    kamal app maintenance
    docker stop $(docker ps -q --filter label=service=$APP --filter label=role)
    ```

    `DOCKER_HOST` from step 1 sends `docker stop` to the server. If no app container runs, `docker stop` only says that it needs an argument. Do not use `kamal app stop`. It removes the app from the proxy, so visitors get a TLS error and no maintenance page.

11. Put the restored database in place. Run one of the two blocks.

    If the original database exists, swap the two. The old database keeps its data under a new name. No group role has that name, so no app role can connect to it.

    ```sh
    docker exec -i -u postgres platform-db psql -X -d postgres -v ON_ERROR_STOP=1 <<SQL
    SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$DB' AND pid <> pg_backend_pid();
    ALTER DATABASE "$DB" RENAME TO "${DB}_old_$(date -u +%Y%m%d)";
    ALTER DATABASE "${DB}_restore" RENAME TO "$DB";
    SQL
    ```

    If the original database is missing, there is nothing to keep. Only rename the restored one.

    ```sh
    docker exec -i -u postgres platform-db psql -X -d postgres -v ON_ERROR_STOP=1 <<SQL
    ALTER DATABASE "${DB}_restore" RENAME TO "$DB";
    SQL
    ```

12. Apply the database settings and grants again. A rename keeps the settings of the new database, not the old one: its connection limit, the `REVOKE` from `PUBLIC` and the `CONNECT` grants. Run the script from the Slipway checkout, with the app's URLs. If the app has its own `--statement-timeout`, `--idle-in-transaction-timeout` or `--connection-limit`, pass the same flags here. A run without them sets the defaults again.

    ```sh
    cd <slipway checkout>
    infisical run --env=prod --projectId=<id of project <app>> -- scripts/app-database.sh "$APP"
    ```

13. Deploy the live SHA from step 9 again, then end maintenance.

    1. Turn GitHub Actions on again, with the value of `allowed_actions` from step 9. Then check that the settings are the ones that you wrote down. Merge nothing until step 14 passes, because a merge can start a deploy of its own.

       ```sh
       gh api -X PUT repos/<owner>/<service-repo>/actions/permissions -F enabled=true -f allowed_actions=<value>
       gh api repos/<owner>/<service-repo>/actions/permissions
       ```

    2. In the service repo, open Actions, then the `deploy` workflow. Run it on `main` with `sha` set to that SHA and `first_deploy` set to `true`. The maintenance page answers 503 on `/version.json`, so a run without `first_deploy` stops.
    3. Wait until the step `Deploy the tested image` is green. If it fails, leave maintenance on. Fix the cause and run the workflow again.
    4. End maintenance within four minutes. The proxy keeps the maintenance page after a deploy, and the last step of the run waits for the public URL.

       ```sh
       cd <app checkout>
       kamal app live
       ```

    If you are too late, only the last step of the run fails. The app is live all the same, and step 14 proves it.

    Do not use `kamal app boot` here. The dump can be older than a migration that the SHA needs. Only a deploy runs the pre-deploy hook, which applies that migration as the owner role. The app role cannot, so the app would not start.

14. Run the `release-check` skill. The app must answer 200 on `/up`.

15. Take a fresh backup now, so that the next drill tests the restored data.

    ```sh
    docker exec -e BACKUP_JITTER_SECONDS=0 "$APP-backup" /backup.sh
    ```

16. After 7 days without problems, delete the old database. Skip this if step 11 had no old database. Stop and ask the owner first. This deletes the data for good.

    ```sh
    docker exec -u postgres platform-db psql -X -d postgres -c "DROP DATABASE \"${DB}_old_<date>\""
    ```

## If the whole server is gone

Replace the server first with [host-replacement.md](host-replacement.md). It boots the platform service and makes each app's empty database. Then, for each app:

1. Run steps 1 to 4 of the procedure.
2. Check that the database is empty. The count must be 0. If it is not, stop and ask the owner. Someone may have restored it already.

   ```sh
   docker exec -u postgres platform-db psql -X -At -d "$DB" -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE c.relkind IN ('r', 'p', 'S', 'v', 'm') AND n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'"
   ```

3. Run steps 6 to 8 with `$DB` in place of `${DB}_restore`. Skip step 5, because the empty database is there already. Skip steps 9 to 16, because there is no old database to swap, and because the next step hands over. Ignore what steps 6 and 8 say about a failure. The next section replaces it.
4. Go on with [host-replacement.md](host-replacement.md). It deploys the app.

### If the restore stops or the receipts differ

Here you restored into `$DB` itself, so there is no `${DB}_restore` to drop.

1. Stop and ask the owner before you go on. The next step deletes the database `$DB`. Say which server, which app and which dump. Check that the app does not run on the new server yet:

   ```sh
   docker ps --filter "label=service=$APP" --filter label=role
   ```

2. Drop the partial database and make it again, empty.

   ```sh
   docker exec -u postgres platform-db psql -X -d postgres -c "DROP DATABASE \"$DB\""
   cd <slipway checkout>
   infisical run --env=prod --projectId=<id of project <app>> -- scripts/app-database.sh "$APP"
   ```

   If the app has its own flags for `scripts/app-database.sh`, pass them here too.

3. If the receipts differed, pick another dump as in step 4 of the procedure. Then run steps 6 to 8 again, with `$DB`.

### If the R2 dumps are gone too

Slipway's nightly R2 dumps hold Postgres databases only. Separate from R2, each Hetzner server has whole-disk backups turned on (`backups = true` in `infra/modules/hetzner-server/main.tf`). A Hetzner whole-disk backup restores the full server disk to its last snapshot, every app and file on it at once. Use it only when the R2 dumps are not available.
