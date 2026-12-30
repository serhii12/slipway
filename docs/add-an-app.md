# Adopt Slipway in a new service

Do these steps for each new app, in its own repo. The workflows and trust rules assume the default branch is `main`. The repo needs its own workflow with the name `ci` that runs on each push to `main`. The templates ship none, because only you know the tests of your app. The deploy waits for it. The app must already serve `GET /up` and `GET /version.json` and accept `ARG GIT_SHA` in its Dockerfile. The image must have a command that applies every pending migration and exits. The pre-deploy hook runs it as the owner role.

On the server, the app must not migrate at start. Its role `<db>_app` has no DDL rights. A start that runs DDL stops with `permission denied for schema public`, and the deploy fails after about two minutes. Only a deploy runs the pre-deploy hook. `kamal app boot` does not, so a restore ends with a deploy too.

The CI smoke test runs no hook. It starts the image as a superuser on an empty database, with only `DATABASE_URL` and `PORT` set. If your `/up` needs the schema, the start command may apply pending migrations there. When nothing is pending, it must run no DDL, not even `CREATE TABLE IF NOT EXISTS`.

`scripts/new-app.sh` does steps 1 to 4, 14 and 15, and prints the entry for step 5. Run it from a Slipway checkout at the commit that you pin. It needs bash 4 or newer, `gh`, `jq` and `patch`. `--help` lists the flags. It is a dry run until you pass `--write`. It checks the repo's OIDC subject prefix with `gh`, stops if the repo still uses the old subject without IDs, and warns if `gh` cannot read the prefix or if the default branch is not `main`. It ends with the steps that are left.

1. Copy `templates/service/.github/`, `templates/service/config/deploy.yml`, `templates/service/.kamal/secrets` and `templates/service/.kamal/hooks/pre-deploy` into the service repo. Keep the hook executable.
2. Replace every `<...>` value in those files. Use a `service` name that no other app on the server uses. Write it as plain text, and give the `app` input of each workflow the same name. Set `MIGRATIONS_TABLE` and `MIGRATIONS_COLUMN` for your migration tool. The template lists common tools. Set `migrate_command` in the hook.
3. Keep the `permissions` block of each job in the copied workflows. A called workflow gets no more permissions than its caller grants. If the repo is private and not on GitHub Enterprise Cloud, set `attest: false`, because GitHub does not support attestations there.
4. Read the IDs of the service repo as in [Find the OIDC subject of a repo](oidc-subjects.md).
5. Add the app to `apps.auto.tfvars.json` in the infra repo, with its `repo` value. Merge. The infra workflow creates the DNS record, the bucket `<prefix>-<app>` with its lock, the tag `tag:ci-<app>` and the app's Tailscale identity. The job summary of the apply shows the app's `TS_CLIENT_ID`, `TS_AUDIENCE` and `R2_BUCKET`.
6. In the backup account, create an R2 API token with Object Read & Write for the bucket `<prefix>-<app>` only.
7. Create an age key pair for this app only: `age-keygen -o <app>-backup.txt`. The public key goes into `AGE_RECIPIENT` in `config/deploy.yml`.
8. In Infisical, create the project `<app>` with the environment `prod`. At `/`, add `CLOUDFLARE_ORIGIN_CERT`, `CLOUDFLARE_ORIGIN_KEY`, `RCLONE_CONFIG_R2_ACCESS_KEY_ID`, `RCLONE_CONFIG_R2_SECRET_ACCESS_KEY` (the token of step 6), `HC_PING_URL` and `HC_DRILL_URL`. Add the three database URLs, each with its own `openssl rand -hex 32` password. `<db>` is the app name with dashes changed to underscores. The slug of the project is not its name. Infisical adds 4 random characters to the name, unless you choose the slug yourself. Copy the slug from the project's **Settings** > **General** for step 13. If you create the project through the API, a slug of your own needs at least 5 characters. So `api` is too short there, and `api-prod` works. The app name stays `api` everywhere else.

   | Secret | Value |
   |---|---|
   | `DATABASE_URL` | `postgres://<db>_app:<password>@platform-db:5432/<db>?sslmode=require` |
   | `MIGRATE_DATABASE_URL` | `postgres://<db>_owner:<password>@platform-db:5432/<db>?sslmode=require` |
   | `BACKUP_DATABASE_URL` | `postgres://<db>_backup:<password>@platform-db:5432/<db>?sslmode=require` |

   If the app uses node-postgres (`pg`), end `DATABASE_URL` and `MIGRATE_DATABASE_URL` with `?uselibpqcompat=true&sslmode=require`. Without the first parameter, node-postgres checks the certificate and fails with `self-signed certificate`. CI does not show this fault, because the smoke test uses `sslmode=disable`. Leave `BACKUP_DATABASE_URL` as it is. `pg_dump` refuses that parameter.

9. Create the project `<app>-drill` with the environment `prod`. At `/`, add `AGE_IDENTITY`, the secret key line of step 7. Save an offline copy of `AGE_IDENTITY` in your password manager before you delete `<app>-backup.txt`. Without that key, nobody can decrypt a dump if Infisical is down. Slipway backs up only the Postgres database, not app Docker volumes.
10. Create the machine identity `<app>-deploy` with OIDC auth, as in [platform-setup.md](platform-setup.md) step 12. Set the subject to `repo:OWNER@OWNER_ID/REPO@REPO_ID:ref:refs/heads/main` and the claim `job_workflow_ref` to `OWNER/slipway/.github/workflows/deploy.yml@*, OWNER/slipway/.github/workflows/rollback.yml@*`. The comma separates two allowed values. Only these two workflows use this identity. Add it to the project `<app>` with the role Viewer, and to no other project.
11. Create the identity `<app>-drill` with the same subject and the claim `job_workflow_ref` set to `OWNER/slipway/.github/workflows/restore-drill.yml@*`. Add it to the project `<app>-drill` with the role Viewer, and to no other project.
12. In Healthchecks.io, create two checks: a daily backup check and a monthly drill check. Put their ping URLs in step 8. Check that each one has an integration that alerts you. A check made through the API has none unless you set `channels`. The free plan holds 20 checks, which is enough for 8 apps next to a self-hosted Infisical and the drift check. See [What it costs](design.md#what-it-costs).
13. In the service repo, set the GitHub variables `TS_CLIENT_ID` and `TS_AUDIENCE` (from step 5), `INFISICAL_IDENTITY_ID`, `INFISICAL_PROJECT`, `INFISICAL_DRILL_IDENTITY_ID` and `INFISICAL_DRILL_PROJECT`. The two `PROJECT` variables take the slugs of steps 8 and 9. With a self-hosted Infisical, also set a seventh, `INFISICAL_API_URL`, to `https://<server>.<tailnet>.ts.net`. Without it, the workflows ask Infisical Cloud. Add no Actions secrets.
14. From a Slipway checkout, run `scripts/pin-slipway.sh --repo <owner>/<slipway-repo> <full-sha> <service repo>`. Read the diff. A SHA must be a commit on the default branch of the Slipway repo. `--allow-unmerged` skips that check. Use it only for a commit that you reviewed.
15. Run it again with `--write`.
16. From a Slipway checkout, on a machine on the tailnet, make the app's database and roles on the server's shared Postgres. The script reads the three URLs and sends the SQL on stdin. It sets a `statement_timeout` of 60 seconds and an `idle_in_transaction_session_timeout` of 5 minutes on `<db>_app` only. Change them with `--statement-timeout` and `--idle-in-transaction-timeout`. A second run reasserts all role attributes, grants and default privileges, and updates the passwords, the two timeouts and the connection limit. Pass the same flags on every run, because each run sets both timeouts and the connection limit.

    ```sh
    DOCKER_HOST=ssh://deploy@<server> infisical run --env=prod --projectId=<id of project <app>> -- scripts/app-database.sh <app>
    ```

17. From the service repo, boot the backup accessory once with the pinned Kamal version in `kamal/Gemfile.lock`. Kamal logs in to GHCR on the server before each boot, so it needs a token with `read:packages`. Log out after the boot, so that no long-lived token stays on the server. If the app comes back after a retirement, do not boot. Follow [retire-an-app.md](retire-an-app.md#bring-an-app-back-under-the-same-name).

    ```sh
    gh auth refresh -s read:packages
    export KAMAL_REGISTRY_PASSWORD="$(gh auth token)"
    infisical run --env=prod --projectId=<id of project <app>> -- kamal accessory boot backup
    kamal registry logout
    ```

18. Merge to `main`. Your `ci` workflow runs, then the deploy workflow. This deploy stops, because it cannot read a live SHA yet.
19. Copy the full SHA of the commit that passed `ci`. Open Actions, then the `deploy` workflow. Run it on `main` with `sha` set to that SHA and `first_deploy` set to `true`. An empty `sha` means the newest commit, which `ci` may not have tested. Never edit the `first_deploy` line in `deploy.yml`. It passes on the input of a manual run, and [host-replacement.md](host-replacement.md) needs that input.
20. Run the `release-check` skill. The release counts only when `/version.json` shows the SHA and `/up` returns 200.
21. Run the restore-drill workflow by hand after the first nightly backup.
22. In UptimeRobot, add a check on `https://<app host>/up` every 5 minutes.
