# Run Infisical on your own server

Slipway starts on Infisical Cloud. Move to a self-hosted Infisical before you add the second app.

## Why the move comes at app 2

Infisical Free allows 5 identities, and human users count as identities [1]. Slipway needs 2 machine identities for the infra repo and 2 for each app. You plus the infra identities plus one app is 5. A second app needs Pro. Pro bills every identity, not only the identities above 5, at $20 a month on annual billing or $23 on monthly billing [1]. At 2 apps that is 7 identities, about $140 to $161 a month.

The open-source core is MIT-licensed. Only the folders named `ee/` have a different license [2]. A self-hosted instance runs without a license key [3]. Its default feature set has no identity limit, no member limit and no project limit [4].

Machine identity OIDC auth for GitHub Actions works in the open-source core:

- The OIDC auth service is in `backend/src/services/identity-oidc-auth/`, outside every `ee/` folder [5]. It checks the license for auth templates and for trusted IP ranges only. Slipway uses neither.
- The identity service refuses custom roles without a license [6]. Slipway gives each identity the built-in role Viewer, so it needs no license.
- The GitHub guide sets the same discovery URL, issuer, subject, audience and claims for any Infisical instance [7].

We checked these files at the pinned version, `v0.167.26`, on 27 December 2026. Newer versions move them to other folders.

Some features are off without a license [4]. They include audit logs, point-in-time recovery, secret rotation, SAML and OIDC sign-in for people, and custom roles. Without a license, self-hosted Infisical has no audit log. You cannot inspect a log inside Infisical to see who read or changed a secret. No step on this page has run on a real account yet.

## How it fits the platform

- Infisical runs on a server of its own, for example `secrets-1`. No app runs there. An app's CI is in the `docker` group on the app's server, which is root on that server [8]. On the Infisical server, that CI could read the secrets of every app. OpenTofu refuses an app on the Infisical server, even one with `ci_enabled: false`.
- Infisical listens on `127.0.0.1:8080` only. `tailscale serve` gives it HTTPS on the tailnet at `https://<server>.<tailnet>.ts.net` [9]. Nothing on the internet can reach it. The Hetzner firewall still opens 80 and 443 to Cloudflare, but nothing listens on the public address.
- The tailnet policy opens port 443 of the Infisical server, and no other port. It opens it to each app's CI tag, the infra runners `tag:ci-infra` and `tag:ci-infra-plan`, and admins. Servers cannot reach it. They get their secrets from CI at deploy time, so a stolen server cannot read Infisical.
- The two infra runner tags are the fields `infra_ci` and `infra_plan_ci` of `tailscale_tags` in `terraform.tfvars`. The defaults fit. If you change one, pass the same tag to the infra workflow, in `apply_tailnet_tag` or `plan_tailnet_tag`. With the default tags, no app may have the name `infra` or `infra-plan`.
- Every workflow that reads secrets joins the tailnet first. The deploy, rollback and drill workflows did that already. The infra workflow joins only when the Infisical URL is not Infisical Cloud.
- Infisical keeps its data in its own Postgres and its job queue in Redis [10]. Both run as Kamal accessories on the same server, from `templates/infisical/`.

## What you need

- A server in `servers` in `terraform.tfvars`, for example `secrets-1`. A `cpx32` (4 vCPU, 8 GB) holds the limits of the template: Infisical 2 GB, Postgres 1 GB, Redis 256 MB and the backup 128 MB. This is below Infisical's guide. For a small deployment, the guide gives 4 GB to each of 2 or more Infisical containers, 8 GB to Postgres and 4 GB to Redis [10]. Slipway runs one container for a few CI logins a day. No live run has tested these limits.
- HTTPS certificates turned on in the Tailscale admin console, under DNS. The certificate name is published in the public Certificate Transparency logs, so the name `<server>.<tailnet>.ts.net` becomes public. The address stays private.
- A password manager that is not Infisical. The values that start Infisical cannot live inside it.

## Set it up

1. In the infra repo, add the server to `servers` and set `infisical_server = "<server>"` in `terraform.tfvars`. No app may name that server, and no app may have the name `infisical`. Merge. The infra workflow creates the server, the tailnet grants and the R2 bucket `<prefix>-infisical` with its lock.
2. In the Tailscale admin console, turn on HTTPS certificates.
3. Make these values and keep them in your password manager:

   ```sh
   openssl rand -base64 32   # ENCRYPTION_KEY. Without it, no backup can be read.
   openssl rand -base64 32   # AUTH_SECRET
   openssl rand -hex 32      # POSTGRES_PASSWORD
   openssl rand -hex 32      # the password of infisical_backup
   age-keygen                # the age key pair of the Infisical backups
   ```

4. Make an R2 API token with Object Read & Write on the bucket `<prefix>-infisical` only. Make two Healthchecks.io checks, one for the backup and one for the drill. Keep the token and the two ping URLs in your password manager.
5. Copy `templates/infisical/` into the infra repo as `infisical/`. Replace every `<...>` value. Pin the backup image with `scripts/pin-slipway.sh`.
6. From a machine on the tailnet, in `infisical/`, put the values in your shell from the password manager. Set:
   - `DB_CONNECTION_URI` to `postgres://infisical:<POSTGRES_PASSWORD>@infisical-db:5432/infisical`.
   - `BACKUP_DATABASE_URL` to `postgres://infisical_backup:<backup password>@infisical-db:5432/infisical`.
7. Boot the database and Redis first, then make the read-only backup role. `printf` is a shell builtin, and the SQL goes on stdin, so the password is in no command line on either machine.

   ```sh
   export KAMAL_REGISTRY_PASSWORD="$(gh auth token)"
   kamal accessory boot db
   kamal accessory boot redis
   printf "CREATE ROLE infisical_backup LOGIN PASSWORD '%s' IN ROLE pg_read_all_data;\n" "<backup password>" \
     | ssh deploy@<server> docker exec -i infisical-db psql -X -q -U infisical -d infisical
   ```

8. Boot Infisical and the backup. Infisical runs its schema migrations when it starts [11].

   ```sh
   kamal accessory boot server
   kamal accessory boot backup
   kamal registry logout
   ```

9. On the server, publish Infisical on the tailnet. `--bg` keeps the setting after a reboot. HTTPS on port 443 is the default mode. Check `tailscale serve status` right after. Confirm that it shows a tailnet-only proxy and that `Funnel` is off. Never run `tailscale funnel` for Infisical.

   ```sh
   ssh root@<server> tailscale serve --bg 8080
   ssh root@<server> tailscale serve status
   ```

10. Open `https://<server>.<tailnet>.ts.net`. Create the admin account. Turn on MFA (2FA) on the admin account right away. In the server admin console, turn off sign-ups for everyone else.
11. Re-create the projects and the machine identities as in [platform-setup.md](platform-setup.md) and [add-an-app.md](add-an-app.md). The identities use OIDC auth with the same subjects and claims as on Infisical Cloud. The new projects get new slugs [15]. Put them in the `INFISICAL_..._PROJECT` variables of each repo, and the new identity IDs in the `INFISICAL_..._IDENTITY_ID` variables. Copy each secret value from the cloud projects.
12. Point the workflows at the new instance. In each service repo and in the infra repo, set the GitHub variable `INFISICAL_API_URL` to `https://<server>.<tailnet>.ts.net`. Each reusable workflow passes it to the `domain` input of the Infisical action [12]. A caller can also set the input `infisical_url`, which wins over the variable. Without either, the workflows use `https://app.infisical.com`.
13. In Tailscale, give the federated identity `infra-plan` the scope `auth_keys` next to `all:read`, and the tag `tag:ci-infra-plan`, or your own `infra_plan_ci` tag. Without them, plan and drift cannot join the tailnet, so they cannot reach Infisical. The identity `infra-apply` mints `tag:ci-infra` already, because `tag:slipway-infra` owns that tag.
14. Run each app's deploy workflow and the infra workflow once. Each must read its secrets from the new instance.
15. Run the restore drill of the Infisical backup, as in [Drill the Infisical backup](#drill-the-infisical-backup). Then delete the cloud projects and identities.

## Backups

The `infisical-backup` accessory is the Slipway backup image. It dumps the Infisical database every night between 03:00 and 03:30 UTC, encrypts it with age and uploads it to the bucket `<prefix>-infisical`. The bucket lock keeps each dump for 35 days. The receipt reads the newest migration from `infisical_migrations`, the table where Infisical's migration tool records each migration [13].

Infisical encrypts secret values with `ENCRYPTION_KEY` before they reach Postgres. A dump without that key restores the structure but no secret. So the password manager must hold:

- `ENCRYPTION_KEY` and `AUTH_SECRET`
- the age private key of the Infisical backups
- the R2 token of the bucket `<prefix>-infisical`
- `POSTGRES_PASSWORD` and the backup role password
- both Healthchecks.io ping URLs
- `TF_VAR_state_passphrase` of the infra repo. Without it, nobody can read the OpenTofu state while Infisical is down.
- every other `TF_VAR_` value of the Infisical project `slipway-infra-apply`, if you set one. A plan without it removes what it configures.

Redis holds the job queue, locks and cache [10]. Slipway uses no secret syncs, rotations or webhooks, so an empty Redis after a restore loses no job that Slipway needs. Hetzner's whole-disk backup covers the Redis data folder too.

## Restore Infisical

The restore drill workflow cannot run for Infisical, because it reads the age key from Infisical. So a person runs the drill.

| Situation | Section |
|---|---|
| Monthly drill | [Drill the Infisical backup](#drill-the-infisical-backup) |
| The server is new and its database is empty | [Restore Infisical on an empty server](#restore-infisical-on-an-empty-server) |
| The server runs, but its database is damaged | Stop and ask the owner. No runbook covers this yet. Do not use the empty-server steps |

The database, its owner and its superuser are all named `infisical`. The container is `infisical-db`. There is no `infisical_owner` role.

### Drill the Infisical backup

This needs the running `infisical-backup` container. It restores into a scratch database and leaves the live one alone.

1. On a machine on the tailnet, set the values. Paste the age private key from your password manager at the prompt.

   ```sh
   APP=infisical DB=infisical OWNER=infisical
   export DOCKER_HOST="ssh://deploy@<server>"
   printf 'age private key: '; read -rs AGE_IDENTITY; echo
   ```

2. Do steps 3 to 8 of [restore.md](restore.md#procedure). In each command, write `infisical-db` for `platform-db`, and `-U infisical` after each `psql` and `pg_restore`. Do not go on to step 9.
3. Only when you saw "receipt matches", report the drill to Healthchecks.io. No workflow does that for Infisical.

   ```sh
   docker exec infisical-backup sh -c 'curl -fsS -m 10 --retry 3 "$HC_DRILL_URL"'
   ```

4. Drop the scratch database. Check the name first. It ends in `_restore`.

   ```sh
   docker exec infisical-db psql -X -U infisical -d postgres -c 'DROP DATABASE infisical_restore'
   ```

5. Delete `expected.txt` and `restored.txt`. Close the shell.

### Restore Infisical on an empty server

Use this after [host-replacement.md](host-replacement.md#replace-the-server-of-a-self-hosted-infisical) made a new server. Infisical is down, so it can hand out no secret. Every value comes from the owner's offline copy, the password manager in [Backups](#backups).

The dump comes through a one-off container of the backup image. It needs only the R2 token, and it runs `sleep` in place of the scheduler. The `infisical-backup` accessory could list the dumps too, but it starts the nightly schedule. A run before the restore has no database role to log in with, so it fails and sends a false alarm. So the accessory boots last.

1. Stop and ask the owner before you start. Say that you restore the newest dump. Everything written after that dump is lost.
2. Check that the owner's offline copy holds every value in the list under [Backups](#backups). If one is missing, stop.
3. On a machine on the tailnet, in `infisical/` of the infra repo, start a new shell. The machine needs `docker`, `age`, `kamal` and `gh`, signed in with `read:packages`. Paste each value from the offline copy at its prompt, so that none lands in the shell history. `BACKUP_PASSWORD` is the password of `infisical_backup`. Do not make new values. A new `ENCRYPTION_KEY` cannot read the old secrets.

   ```sh
   for name in ENCRYPTION_KEY AUTH_SECRET POSTGRES_PASSWORD BACKUP_PASSWORD RCLONE_CONFIG_R2_ACCESS_KEY_ID RCLONE_CONFIG_R2_SECRET_ACCESS_KEY HC_PING_URL HC_DRILL_URL; do printf '%s: ' "$name"; read -rs "$name"; echo; export "$name"; done
   ```

   Then set the values that follow from them.

   ```sh
   export DB_CONNECTION_URI="postgres://infisical:$POSTGRES_PASSWORD@infisical-db:5432/infisical"
   export BACKUP_DATABASE_URL="postgres://infisical_backup:$BACKUP_PASSWORD@infisical-db:5432/infisical"
   export KAMAL_REGISTRY_PASSWORD="$(gh auth token)"
   ```

4. Paste the age private key at the prompt. Do not write it to a file.

   ```sh
   printf 'age private key: '; read -rs AGE_IDENTITY; echo
   ```

5. Boot the database and Redis only. Do not boot `server` yet. Infisical would make its own tables, and the restore would fail.

   ```sh
   kamal accessory boot db
   kamal accessory boot redis
   ```

6. Pull the backup image on the server. Use the `image` of `backup` in `config/deploy.yml`, with its tag and digest. Kamal logged the server in to GHCR in step 5.

   ```sh
   BACKUP_IMAGE='<image of backup in config/deploy.yml>'
   ssh deploy@<server> docker pull "$BACKUP_IMAGE"
   ```

7. Start the one-off container. `-e NAME` without a value takes the value from your shell, so no secret is in a command line. The other values are those of `backup` in `config/deploy.yml`.

   ```sh
   export DOCKER_HOST="ssh://deploy@<server>"
   docker run -d --rm --name infisical-restore --memory 128m --entrypoint sleep \
     -e R2_BUCKET='<R2_BUCKET>' \
     -e RCLONE_CONFIG_R2_TYPE=s3 -e RCLONE_CONFIG_R2_PROVIDER=Cloudflare \
     -e RCLONE_CONFIG_R2_ENDPOINT='https://<backup-account-id>.r2.cloudflarestorage.com' \
     -e RCLONE_CONFIG_R2_REGION=auto -e RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true \
     -e RCLONE_CONFIG_R2_ACCESS_KEY_ID -e RCLONE_CONFIG_R2_SECRET_ACCESS_KEY \
     "$BACKUP_IMAGE" infinity
   ```

8. List the newest dumps with the time when R2 stored each one.

   ```sh
   docker exec infisical-restore sh -c 'rclone lsf --use-server-modtime --format tp --include "*.dump.age" "r2:$R2_BUCKET/infisical/"' | sort | tail -n 5
   ```

9. Take the newest dump, or an older one if the owner agreed to that. Its name is the part after the `;`. It must match its upload time within a few hours. If it does not, something other than `backup.sh` wrote it, so stop and ask the owner. Set `KEY` to its name without `.dump.age`.

   ```sh
   KEY=<stamp>
   ```

10. Check that the new database is ready and empty. The first command must say "accepting connections". The second must print `0`. If it prints another number, stop. This is not an empty server.

    ```sh
    docker exec infisical-db pg_isready -h 127.0.0.1 -U infisical
    docker exec infisical-db psql -XAt -U infisical -d infisical -c 'SELECT count(*) FROM pg_stat_user_tables'
    ```

11. Stream the dump through your machine into the database `infisical`. The plaintext exists only in the pipe. The restore is one transaction, so an error leaves the database empty. Fix the cause and run the block again.

    ```sh
    docker exec infisical-restore sh -c "rclone cat \"r2:\$R2_BUCKET/infisical/$KEY.dump.age\"" \
      | age -d -i <(printf '%s\n' "$AGE_IDENTITY") \
      | docker exec -i infisical-db pg_restore -U infisical -d infisical \
          --no-owner --no-privileges --single-transaction
    ```

12. Compute a receipt of the restored database, and get the stored one.

    ```sh
    docker exec infisical-restore sh -c 'cat /migration.sql; sed "/^.ir /d" /receipt.sql' \
      | docker exec -i infisical-db psql -U infisical -d infisical -XAt -v ON_ERROR_STOP=1 \
          -v mschema=public -v mtable=infisical_migrations -v mcol=id -f - >restored.txt
    docker exec infisical-restore sh -c "rclone cat \"r2:\$R2_BUCKET/infisical/$KEY.receipt.txt\"" >expected.txt
    ```

13. Compare the receipts. They must match exactly, and the `migration=` line must have a value.

    ```sh
    grep '^migration=.' expected.txt && diff expected.txt restored.txt && echo "receipt matches"
    ```

    If you do not see "receipt matches", stop and ask the owner. Do not boot Infisical on this database. If the owner picks another dump, delete this copy and make the database again. Nothing else uses it yet.

    ```sh
    docker exec infisical-db psql -X -U infisical -d postgres -c 'DROP DATABASE infisical' -c 'CREATE DATABASE infisical OWNER infisical'
    ```

    Then go back to step 9.

14. Remove the one-off container and the two files. The container holds the R2 token.

    ```sh
    docker rm -f infisical-restore
    rm expected.txt restored.txt
    unset DOCKER_HOST AGE_IDENTITY
    ```

15. Make the read-only backup role. A dump holds no roles.

    ```sh
    printf "CREATE ROLE infisical_backup LOGIN PASSWORD '%s' IN ROLE pg_read_all_data;\n" "$BACKUP_PASSWORD" \
      | ssh deploy@<server> docker exec -i infisical-db psql -X -q -U infisical -d infisical
    ```

16. Boot Infisical. Then publish it on the tailnet and verify that `Funnel` is off.

    ```sh
    kamal accessory boot server
    ssh root@<server> tailscale serve --bg 8080
    ssh root@<server> tailscale serve status
    ```

17. Open `https://<server>.<tailnet>.ts.net`. Sign in and open one secret. A wrong `ENCRYPTION_KEY` shows here first. If the secret does not open, stop. Do not go on to the backup.
18. Boot the scheduled backup, then log out of GHCR.

    ```sh
    kamal accessory boot backup
    kamal registry logout
    ```

19. Run one backup by hand. It must end without an error, and the check in Healthchecks.io must show the ping.

    ```sh
    ssh deploy@<server> docker exec -e BACKUP_JITTER_SECONDS=0 infisical-backup /backup.sh
    ```

20. Close the shell. If you came from [host-replacement.md](host-replacement.md#replace-the-server-of-a-self-hosted-infisical), go on with step 13 there.

## Upgrades

Infisical releases often [14]. Move the pin only to a release that is at least 7 days old, as for every other pin in Slipway. Dependabot does not read Kamal files, so you move it by hand.

1. Take a fresh dump: `ssh deploy@<server> docker exec -e BACKUP_JITTER_SECONDS=0 infisical-backup /backup.sh`.
2. Read the upgrade notes for every release between the two versions [11].
3. Change the image tag and digest of `server` in `infisical/config/deploy.yml`.
4. Run `kamal accessory reboot server`. Infisical applies its migrations when it starts.
5. Read the logs: `kamal accessory logs server --lines 200`. Sign in and read one secret.
6. Run one deploy workflow and one plan.

Do not run an older Infisical on a database that a newer one migrated. To go back, you need the dump from step 1 and the older image [11]. That replaces a live database, so stop and ask the owner first.

Postgres and Redis upgrades follow the same steps. A Postgres major upgrade also changes the backup image, so it is a planned migration, as for the apps.

## Sources

1. Infisical, Pricing. https://infisical.com/pricing (read 20 December 2026)
2. Infisical repository, LICENSE. https://github.com/Infisical/infisical/blob/main/LICENSE
3. Infisical Docs, Self-hosted licensing. https://infisical.com/docs/self-hosting/ee
4. Infisical repository, default features without a license, `getDefaultOnPremFeatures`. https://github.com/Infisical/infisical/blob/v0.167.26/backend/src/domains/platform/license/ee/services/license-policy/default-features.ts
5. Infisical repository, OIDC auth service for machine identities. https://github.com/Infisical/infisical/tree/v0.167.26/backend/src/services/identity-oidc-auth
6. Infisical repository, identity service (custom roles need RBAC). https://github.com/Infisical/infisical/blob/v0.167.26/backend/src/services/identity/identity-service.ts and https://github.com/Infisical/infisical/blob/v0.167.26/backend/src/services/identity-v2/identity-service.ts
7. Infisical Docs, OIDC auth for GitHub. https://infisical.com/docs/documentation/platform/identities/oidc-auth/github
8. Docker Docs, Linux post-installation steps. https://docs.docker.com/engine/install/linux-postinstall/
9. Tailscale Docs, Tailscale Serve. https://tailscale.com/kb/1312/serve
10. Infisical Docs, System requirements. https://infisical.com/docs/self-hosting/configuration/requirements
11. Infisical Docs, Upgrade Infisical instance. https://infisical.com/docs/self-hosting/guides/upgrading-infisical
12. Infisical, secrets-action v1.0.18, input `domain`. https://github.com/Infisical/secrets-action/blob/v1.0.18/action.yaml
13. Infisical repository, knexfile (`tableName: "infisical_migrations"`). https://github.com/Infisical/infisical/blob/main/backend/src/db/knexfile.ts
14. Infisical, releases. https://github.com/Infisical/infisical/releases
15. Infisical v0.167.26, project slugs (the name plus 4 random characters, unless you choose one). https://github.com/Infisical/infisical/blob/v0.167.26/backend/src/domains/platform/projects/ce/models/project.ts
