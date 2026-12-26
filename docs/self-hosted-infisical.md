# Run Infisical on your own server

Slipway starts on Infisical Cloud. Move to a self-hosted Infisical before you add the second app.

## Why the move comes at app 2

Infisical Free allows 5 identities, and human users count as identities [1]. Slipway needs 2 machine identities for the infra repo and 2 for each app. You plus the infra identities plus one app is 5. A second app needs Pro. Pro bills every identity, not only the identities above 5, at $20 a month on annual billing or $23 on monthly billing [1]. At 2 apps that is 7 identities, about $140 to $161 a month.

The open-source core is MIT-licensed. Only the folders named `ee/` have a different license [2]. A self-hosted instance runs without a license key [3]. Its default feature set has no identity limit, no member limit and no project limit [4].

Machine identity OIDC auth for GitHub Actions works in the open-source core:

- The OIDC auth service is in `backend/src/domains/platform/machine-identities/ce/`, outside every `ee/` folder [5]. It has no license check.
- The plan rules for identities refuse only custom roles without RBAC [6]. Slipway gives each identity the built-in role Viewer, so it needs no license.
- The GitHub guide sets the same discovery URL, issuer, subject, audience and claims for any Infisical instance [7].

We checked these files at Infisical commit `d41e1f55abd8de257876e2b7f0e333f001d03e94` on 20 December 2026.

Some features are off without a license [4]. Slipway uses none of them. They include audit logs, point-in-time recovery, secret rotation, SAML and OIDC sign-in for people, and custom roles.

## How it fits the platform

- Infisical runs on a server of its own, for example `secrets-1`. No app runs there. An app's CI is in the `docker` group on the app's server, which is root on that server [8]. On the Infisical server, that CI could read the secrets of every app. OpenTofu refuses an app on the Infisical server, even one with `ci_enabled: false`.
- Infisical listens on `127.0.0.1:8080` only. `tailscale serve` gives it HTTPS on the tailnet at `https://<server>.<tailnet>.ts.net` [9]. Nothing on the internet can reach it. The Hetzner firewall still opens 80 and 443 to Cloudflare, but nothing listens on the public address.
- The tailnet policy opens port 443 of the Infisical server, and no other port. It opens it to each app's CI tag, the infra runners `tag:ci-infra` and `tag:ci-infra-plan`, and admins. Servers cannot reach it. They get their secrets from CI at deploy time, so a stolen server cannot read Infisical.
- The two infra runner tags are the fields `infra_ci` and `infra_plan_ci` of `tailscale_tags` in `terraform.tfvars`. The defaults fit. If you change one, pass the same tag to the infra workflow, in `apply_tailnet_tag` or `plan_tailnet_tag`. With the default tags, no app may have the name `infra` or `infra-plan`.
- Every workflow that reads secrets joins the tailnet first. The deploy, rollback and drill workflows did that already. The infra workflow joins only when the Infisical URL is not Infisical Cloud.
- Infisical keeps its data in its own Postgres and its job queue in Redis [10]. Both run as Kamal accessories on the same server, from `templates/infisical/`.

## What you need

- A server in `servers` in `terraform.tfvars`, for example `secrets-1`. Infisical's guide gives 4 GB of memory to each Infisical container in production [10]. A `cpx32` (4 vCPU, 8 GB) has room for all of it. The limits are Infisical 2 GB, Postgres 1 GB, Redis 256 MB and the backup 128 MB.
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

9. On the server, publish Infisical on the tailnet. `--bg` keeps the setting after a reboot. HTTPS on port 443 is the default mode.

   ```sh
   ssh root@<server> tailscale serve --bg 8080
   ```

10. Open `https://<server>.<tailnet>.ts.net`. Create the admin account. In the server admin console, turn off sign-ups for everyone else.
11. Re-create the projects and the machine identities as in the README. The identities use OIDC auth with the same subjects and claims as on Infisical Cloud. Copy each secret value from the cloud projects.
12. Point the workflows at the new instance. In each service repo and in the infra repo, set the GitHub variable `INFISICAL_API_URL` to `https://<server>.<tailnet>.ts.net`. Each reusable workflow passes it to the `domain` input of the Infisical action [12]. A caller can also set the input `infisical_url`, which wins over the variable. Without either, the workflows use `https://app.infisical.com`.
13. In Tailscale, give the federated identity `infra-plan` the scope `auth_keys` next to `all:read`, and the tag `tag:ci-infra-plan`, or your own `infra_plan_ci` tag. Without them, plan and drift cannot join the tailnet, so they cannot reach Infisical. The identity `infra-apply` mints `tag:ci-infra` already, because `tag:slipway-infra` owns that tag.
14. Run each app's deploy workflow and the infra workflow once. Each must read its secrets from the new instance.
15. Run the restore drill of the Infisical backup, as in [Restore Infisical](#restore-infisical). Then delete the cloud projects and identities.

## Backups

The `infisical-backup` accessory is the Slipway backup image. It dumps the Infisical database every night between 03:00 and 03:30 UTC, encrypts it with age and uploads it to the bucket `<prefix>-infisical`. The bucket lock keeps each dump for 35 days. The receipt reads the newest migration from `infisical_migrations`, the table where Infisical's migration tool records each migration [13].

Infisical encrypts secret values with `ENCRYPTION_KEY` before they reach Postgres. A dump without that key restores the structure but no secret. So the password manager must hold:

- `ENCRYPTION_KEY` and `AUTH_SECRET`
- the age private key of the Infisical backups
- the R2 token of the bucket `<prefix>-infisical`
- `POSTGRES_PASSWORD` and the backup role password
- `TF_VAR_state_passphrase` of the infra repo. Without it, nobody can read the OpenTofu state while Infisical is down.

Redis holds the job queue, locks and cache [10]. Slipway uses no secret syncs, rotations or webhooks, so an empty Redis after a restore loses no job that Slipway needs. Hetzner's whole-disk backup covers the Redis data folder too.

## Restore Infisical

Use this procedure for the monthly drill and after a loss. The restore drill workflow cannot run for Infisical, because it reads the age key from Infisical.

1. On a machine on the tailnet, read the age private key from your password manager into a shell variable.
2. Restore the newest dump into a scratch database, as in [restore.md](restore.md), steps 3 to 8. Use `infisical-backup` as the backup container and `infisical-db` as the database container. Add `-U infisical` to each `psql` and `pg_restore`, because the superuser of `infisical-db` is `infisical`. Compare the receipt.
3. For a real loss: boot a new `infisical-db`, restore the dump into the database `infisical`, then boot `infisical-server` with the same `ENCRYPTION_KEY` and `AUTH_SECRET`.
4. Sign in and open one secret. A wrong `ENCRYPTION_KEY` shows here first.

## Upgrades

Infisical releases often [14]. Move the pin only to a release that is at least 7 days old, as for every other pin in Slipway. Dependabot does not read Kamal files, so you move it by hand.

1. Take a fresh dump: `ssh deploy@<server> docker exec -e BACKUP_JITTER_SECONDS=0 infisical-backup /backup.sh`.
2. Read the upgrade notes for every release between the two versions [11].
3. Change the image tag and digest of `server` in `infisical/config/deploy.yml`.
4. Run `kamal accessory reboot server`. Infisical applies its migrations when it starts.
5. Read the logs: `kamal accessory logs server --lines 200`. Sign in and read one secret.
6. Run one deploy workflow and one plan.

Do not run an older Infisical on a database that a newer one migrated. To go back, restore the dump from step 1 and boot the older image [11].

Postgres and Redis upgrades follow the same steps. A Postgres major upgrade also changes the backup image, so it is a planned migration, as for the apps.

## Sources

1. Infisical, Pricing. https://infisical.com/pricing (read 20 December 2026)
2. Infisical repository, LICENSE. https://github.com/Infisical/infisical/blob/main/LICENSE
3. Infisical Docs, Self-hosted licensing. https://infisical.com/docs/self-hosting/ee
4. Infisical repository, default features without a license, `getDefaultOnPremFeatures`. https://github.com/Infisical/infisical/blob/main/backend/src/domains/platform/license/ee/services/license-policy/default-features.ts
5. Infisical repository, OIDC auth service for machine identities. https://github.com/Infisical/infisical/tree/main/backend/src/domains/platform/machine-identities/ce/services/oidc-auth
6. Infisical repository, identity plan rules (`CUSTOM_ROLE_NEEDS_RBAC`). https://github.com/Infisical/infisical/blob/main/backend/src/domains/platform/machine-identities/ce/services/helpers/identity-plan-rules.ts
7. Infisical Docs, OIDC auth for GitHub. https://infisical.com/docs/documentation/platform/identities/oidc-auth/github
8. Docker Docs, Linux post-installation steps. https://docs.docker.com/engine/install/linux-postinstall/
9. Tailscale Docs, Tailscale Serve. https://tailscale.com/kb/1312/serve
10. Infisical Docs, System requirements. https://infisical.com/docs/self-hosting/configuration/requirements
11. Infisical Docs, Upgrade Infisical instance. https://infisical.com/docs/self-hosting/guides/upgrading-infisical
12. Infisical, secrets-action v1.0.18, input `domain`. https://github.com/Infisical/secrets-action/blob/v1.0.18/action.yaml
13. Infisical repository, knexfile (`tableName: "infisical_migrations"`). https://github.com/Infisical/infisical/blob/main/backend/src/db/knexfile.ts
14. Infisical, releases. https://github.com/Infisical/infisical/releases
