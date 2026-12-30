# Secret rotation

Almost every secret value lives in Infisical. The bootstrap secrets of a self-hosted Infisical live in your password manager instead, because they start Infisical itself. GitHub holds only identifiers. OpenTofu reads provider tokens from the environment and stores none of them in code.

Rotating a simple app secret is one Infisical edit and one redeploy, with no infrastructure apply. Database passwords, R2 backup tokens and age keys take extra steps, listed in [Procedures](#procedures).

## Rules

- Each secret has an owner, a scope and a rotate-by date.
- Write the rotate-by date in the Infisical secret comment when you create or rotate the secret.
- Keep a non-secret expiry ledger (for example `secret-dates.md`) in the private infra repo with each secret's name, owner, scope and rotate-by date. Put no secret values in it. The read-only `maintenance` skill cannot read Infisical, so it reads that ledger to find dates falling in the next 30 days. Without a ledger, the skill reports rotate-by dates as unknown.
- Rotate at once when a secret may have leaked. Do not wait for the date.

Owner roles: the platform owner runs the servers and the infra repo. The app owner runs one service repo. In a one-person shop, both are you.

No procedure on this page has run on a real account yet.

## App secrets, Infisical project `<app>`

Only the app's deploy identity can read this project.

| Secret | Owner | Scope | Rotate by |
|---|---|---|---|
| `DATABASE_URL` | app owner | `<db>_app` on `platform-db`: rows of the app's own database only | 180 days after creation |
| `MIGRATE_DATABASE_URL` | app owner | `<db>_owner` on `platform-db`: owns the app's database and schema. Only the pre-deploy hook reads it. | 180 days after creation |
| `BACKUP_DATABASE_URL` | app owner | `<db>_backup` on `platform-db`: reads the app's own database only | 180 days after creation |
| `CLOUDFLARE_ORIGIN_CERT`, `CLOUDFLARE_ORIGIN_KEY` | platform owner | TLS between Cloudflare and kamal-proxy. Create one pair per app host (recommended), or one shared pair for the zone ([design.md](design.md#apps-on-one-zone-share-one-tls-key)). | 30 days before the certificate expires |
| `RCLONE_CONFIG_R2_ACCESS_KEY_ID`, `RCLONE_CONFIG_R2_SECRET_ACCESS_KEY` | platform owner | object read and write on the bucket `<prefix>-<app>` only | 90 days after creation |
| `HC_PING_URL`, `HC_DRILL_URL` | app owner | one Healthchecks.io check each | only after a leak |

Each URL is `postgres://<role>:<password>@platform-db:5432/<db>?sslmode=require`. `<db>` is the app name with dashes changed to underscores. Each password is at least 24 characters from `A-Z a-z 0-9 . _ ~ -`. `openssl rand -hex 32` makes one. An app that uses node-postgres also needs `uselibpqcompat=true` in the first two URLs, as [add-an-app.md](add-an-app.md) tells in step 8. `scripts/app-database.sh` refuses other characters, because they would need escaping.

## Platform service secrets, Infisical project `slipway-platform`

People read this project with the Infisical CLI. No machine identity reads it, so it costs no identity.

| Secret | Owner | Scope | Rotate by |
|---|---|---|---|
| `POSTGRES_PASSWORD` | platform owner | the superuser of `platform-db` on every server. `pg_hba.conf` refuses every network login as the superuser, so it works on no connection. | only after a leak |
| `OTEL_BACKEND_USER`, `OTEL_BACKEND_TOKEN` | platform owner | write to the telemetry backend | 365 days after creation |

## Drill secret, Infisical project `<app>-drill`

Only the app's drill identity can read this project.

| Secret | Owner | Scope | Rotate by |
|---|---|---|---|
| `AGE_IDENTITY` | platform owner | decrypts every dump of this app, and of no other app | 365 days after creation |

## Platform secrets, Infisical project `slipway-infra-apply`

Only the infra apply identity can read this project, and only from the GitHub environment `infra-apply`.

| Secret | Owner | Scope | Rotate by |
|---|---|---|---|
| `HCLOUD_TOKEN` | platform owner | read and write in the production Hetzner project | 90 days after creation |
| `CLOUDFLARE_API_TOKEN` | platform owner | DNS, zone settings, Zone WAF and SSL and Certificates write on the traffic zone, Workers R2 Storage Write on the backup account. It is the only token that can edit or remove a bucket lock. | 90 days after creation |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | platform owner | object read and write on the state bucket only | 90 days after creation |
| `TF_VAR_state_passphrase` | platform owner | decrypts OpenTofu state and plans | 365 days after creation |
| `GITHUB_ADMIN_TOKEN` | platform owner | repository administration on the listed service repos | when GitHub expires it, at most 90 days |
| `TF_VAR_origin_pull_certificate` (optional) | platform owner | client certificate and key, as JSON with `certificate` and `private_key`, that Cloudflare presents to the origin | 30 days before the certificate expires. Cloudflare sends an expiry notice 30 and 14 days before. |

## Plan secrets, Infisical project `slipway-infra-plan`

The infra plan identity reads this project from any ref of the infra repo, pull requests too. So every token here is read-only.

| Secret | Owner | Scope | Rotate by |
|---|---|---|---|
| `HCLOUD_TOKEN` | platform owner | read in the production Hetzner project | 90 days after creation |
| `CLOUDFLARE_API_TOKEN` | platform owner | the same groups as the apply token, with read only | 90 days after creation |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | platform owner | object read on the state bucket only | 90 days after creation |
| `TF_VAR_state_passphrase` | platform owner | the same value as in `slipway-infra-apply` | with the apply copy |
| `GITHUB_READ_TOKEN` | platform owner | repository administration, read-only, on the listed service repos | when GitHub expires it, at most 90 days |
| `HC_DRIFT_URL` (optional) | platform owner | one Healthchecks.io check. The nightly drift job pings it. | only after a leak |

## Self-hosted Infisical bootstrap secrets, password manager

These values start the self-hosted Infisical server (`templates/infisical/.kamal/secrets`), so they cannot live inside Infisical. Keep them in a password manager outside Infisical.

| Secret | Owner | Scope | Rotate by |
|---|---|---|---|
| `ENCRYPTION_KEY` | platform owner | encrypts secret values in Infisical Postgres. A new key cannot read old dumps without re-encryption. | only after a leak or planned re-encryption |
| `AUTH_SECRET` | platform owner | signs Infisical user sessions and tokens | 365 days after creation |
| `POSTGRES_PASSWORD` | platform owner | superuser password for `infisical-db` | 180 days after creation |
| `DB_CONNECTION_URI` | platform owner | `infisical` app connection URL to `infisical-db` | with `POSTGRES_PASSWORD`, 180 days |
| `BACKUP_DATABASE_URL` | platform owner | read-only `infisical_backup` role on `infisical-db` | 180 days after creation |
| `RCLONE_CONFIG_R2_ACCESS_KEY_ID`, `RCLONE_CONFIG_R2_SECRET_ACCESS_KEY` | platform owner | object read and write on the bucket `<prefix>-infisical` only | 90 days after creation |
| `HC_PING_URL`, `HC_DRILL_URL` | platform owner | Healthchecks.io checks for Infisical backups and drills | only after a leak |
| Infisical `AGE_IDENTITY` (offline copy) | platform owner | decrypts every dump of the Infisical database | 365 days after creation |

`KAMAL_REGISTRY_PASSWORD` in `templates/infisical/.kamal/secrets` reads your current GitHub CLI credential from `gh auth token`. Its lifetime depends on how you logged in to `gh`. Always run `kamal registry logout` after booting or rebooting accessories.

## Operator SSH key

| Key | Owner | Scope | Rotate by |
|---|---|---|---|
| `operator_public_key` (and its private key) | platform owner | OpenSSH login as `deploy` when Tailscale SSH is off | 365 days after creation, or at once after a laptop loss or leak |

## Values that need no rotation

- `KAMAL_REGISTRY_PASSWORD` is the job's `GITHUB_TOKEN`. It dies when the job ends.
- CI logs in to servers with Tailscale SSH. No SSH key exists for CI.
- The tailnet auth key of a new server is single-use and expires after one hour.
- CI joins the tailnet and reads Infisical with short-lived GitHub OIDC tokens.
- The GitHub variables of the service repos and the infra repo are identifiers, not secrets.

## Procedures

### A database password

The app's open connections keep working after a password change, because Postgres checks the password only when a connection opens. New connections fail from step 3 until the app has the new URL in step 4. Keep the steps close together.

Before step 1, read the live SHA of the app from `https://<app host>/version.json`. Step 4 needs it.

1. Create a new password: `openssl rand -hex 32`.
2. Update the URL in the Infisical project `<app>`: `DATABASE_URL`, `MIGRATE_DATABASE_URL` or `BACKUP_DATABASE_URL`.
3. From a Slipway checkout on the tailnet, set the passwords on the server. The script sets all three from the URLs, so the unchanged ones stay the same. If the app has its own `--statement-timeout`, `--idle-in-transaction-timeout` or `--connection-limit`, pass the same flags here. A run without them sets the defaults again.

   ```sh
   DOCKER_HOST=ssh://deploy@<server> infisical run --env=prod --projectId=<id of project <app>> -- scripts/app-database.sh <app>
   ```

4. Run the `deploy` workflow by hand on `main` with `sha` set to the live SHA. Do not re-run an old workflow run. The deploy skips a commit that is older than the live one, and then the app keeps the old URL. The app reads the new URL at this deploy. With `attest: true`, the run verifies the image of that commit and deploys it without a build. With `attest: false`, it builds the commit again, so the tag gets a new digest.
5. From the app repo, reboot the backup accessory. Accessories read new env only on reboot. Kamal logs in to GHCR first, so give it a token with `read:packages`, then log out.

   ```sh
   export KAMAL_REGISTRY_PASSWORD="$(gh auth token)"
   infisical run --env=prod --projectId=<id of project <app>> -- kamal accessory reboot backup
   kamal registry logout
   ```

6. Run the `release-check` skill.

### CI access to a server

CI has no SSH key. The app's Tailscale identity gives the access.

If the repo leaked or misbehaves, follow [retire-an-app.md](retire-an-app.md#cut-off-an-apps-ci-in-an-emergency). It closes GitHub Actions, Infisical, Tailscale and R2 in the right order.

To close only the tailnet, with no emergency:

1. Set `"ci_enabled": false` for the app in `apps.auto.tfvars.json` and merge. The apply deletes the app's Tailscale identity and its access in the tailnet policy. The DNS record and the backup bucket stay.
2. In the Tailscale admin console, revoke the auth keys and remove the devices with the tag `tag:ci-<app>`.

Until you set it to `true` again, the app's repo cannot deploy, roll back or run the restore drill. After that, the app has a new identity, so copy the new `ts_client_ids` and `ts_audiences` values into `TS_CLIENT_ID` and `TS_AUDIENCE` of the service repo.

Do not remove the app from `apps.auto.tfvars.json` to cut off its CI. That deletes its DNS record and makes OpenTofu forget its backup bucket.

### The operator SSH key

`operator_public_key` is for OpenSSH when Tailscale SSH is off. Nothing else has a key on the server. OpenTofu ignores a new key on an existing server, because the provider would replace the server for it. So you change each existing server by hand.

1. Make a new key pair. Put the public key in `operator_public_key` in `terraform.tfvars` and open a pull request. The plan must replace `hcloud_ssh_key.operator` and change no server. Merge it. New servers get the new key.
2. On each existing server, read the keys of `deploy`. Only the operator key belongs there.

   ```sh
   ssh deploy@<server> cat .ssh/authorized_keys
   ```

3. Write the new public key over the old one.

   ```sh
   ssh deploy@<server> 'cat > .ssh/authorized_keys' <new-key.pub
   ```

4. Read the file again. It must hold the new key only. Then delete the old private key.

### The R2 backup token

1. In Cloudflare, create a new R2 token with Object Read & Write on the bucket `<prefix>-<app>` only.
2. Update both `RCLONE_CONFIG_R2_*` values in the Infisical project `<app>`.
3. Reboot the backup accessory of that app as in the database procedure, step 5.
4. Run the backup once by hand: `ssh deploy@<server> docker exec -e BACKUP_JITTER_SECONDS=0 <app>-backup /backup.sh`. The setting skips the nightly start delay. It must end without an error, and the backup check in Healthchecks.io must show the ping. If not, stop and keep the old token.
5. Delete the old token in Cloudflare.

### The age identity

Each app has its own age key. By default, R2 locks each dump for 35 days and expires it after 42 days (`lock_days` and `expire_days` in `infra/modules/r2-backups/variables.tf`). An age identity file can hold several keys, so old dumps stay readable until they expire.

WARNING: Rebooting a backup accessory is a change on a live server. Stop and ask the owner before step 5.

1. Create a new key: `age-keygen -o new.txt`. Note the public key that it prints.
2. Save the new secret key line in your offline copy in your password manager, alongside the old key line. Confirm you can read both lines back before you go on.
3. In the Infisical project `<app>-drill`, set `AGE_IDENTITY` to the new secret key line, then the old secret key line, on two lines. Delete `new.txt` once both copies are saved and checked.
4. Set `AGE_RECIPIENT` in the app's `config/deploy.yml` to the new public key. Merge the change.
5. Reboot the backup accessory as in [A database password](#a-database-password), step 5.
6. Keep the old key in both Infisical and your offline copy while any dump made with it can still be needed (at least `expire_days`, 42 days by default).
7. Once no dump needs the old key, remove the old line from `AGE_IDENTITY` in Infisical and from your offline copy.

### The OpenTofu state passphrase

OpenTofu reads old state with a fallback key while it writes new state with the new key.

1. In `infra/envs/prod/main.tf`, add a second `key_provider` and `method` for the new passphrase. Add a `fallback` block with the old method to `state` and `plan`.
2. Store the new passphrase in both infra projects, next to the old one.
3. Run a plan and an apply. OpenTofu writes the state with the new key.
4. Remove the old key provider, the old method and the `fallback` blocks.
5. Remove the old passphrase from Infisical.

### Provider tokens

1. Create the new token with the same scope.
2. Update it in the Infisical project that holds it: `slipway-infra-apply` for a write token, `slipway-infra-plan` for a read token.
3. Run the infra workflow. A read token must pass a plan. A write token must pass an apply.
4. Delete the old token at the provider.

### Cloudflare Origin CA certificates

Cloudflare sends no notice before an Origin CA certificate expires. Track its expiry date in your non-secret expiry ledger. Create one certificate per app host (recommended) so rotating one app does not touch others.

1. In Cloudflare, create a new Origin CA certificate for the app host (or for the zone if you share one).
2. Update `CLOUDFLARE_ORIGIN_CERT` and `CLOUDFLARE_ORIGIN_KEY` in the Infisical project `<app>`. If you share one zone certificate, update every app project on that zone.
3. Read the verified live SHA of each updated app from `https://<app host>/version.json` (or from the server as in [restore.md](restore.md#procedure), step 9.3).
4. Stop and ask the owner before deploying. For each updated app, run the `deploy` workflow by hand on `main` with `sha` set to that live SHA. Do not rely on a re-run of the last workflow run. With `attest: true`, it reuses the verified image. With `attest: false`, it rebuilds that commit.
5. Run the `release-check` skill on each updated app. Confirm that the public URL answers 200 on `/up` and `/version.json`.
6. Revoke the old Origin CA certificate in Cloudflare.

### Telemetry backend token (`OTEL_BACKEND_TOKEN`)

WARNING: Rebooting `platform-otel` drops telemetry during the restart. Stop and ask the owner before rebooting on each server.

1. Create a new write token (and user if needed) at your telemetry backend.
2. Update `OTEL_BACKEND_TOKEN` (and `OTEL_BACKEND_USER` if changed) in the Infisical project `slipway-platform`.
3. From `platform/` in the infra repo, reboot `platform-otel` on each server.

   ```sh
   export KAMAL_REGISTRY_PASSWORD="$(gh auth token)"
   infisical run --env=prod --projectId=<id of project slipway-platform> -- kamal accessory reboot otel -d <server>
   kamal registry logout -d <server>
   ```

4. Check that traces, metrics and logs from each server arrive at the telemetry backend.
5. Revoke the old token at the telemetry backend.

### Platform Postgres superuser password (`POSTGRES_PASSWORD`)

`pg_hba.conf` blocks all network logins as `postgres`, so rotate `POSTGRES_PASSWORD` only after a leak.

WARNING: Rebooting `platform-db` stops the database of every app on that server. Stop and ask the owner first and pick a quiet hour.

1. Generate a new password: `openssl rand -hex 32`.
2. Update `POSTGRES_PASSWORD` in the Infisical project `slipway-platform`.
3. On each server, update the `postgres` role password inside `platform-db` over stdin so no password appears in a command line.

   ```sh
   printf "\\set pw '%s'\nSET log_statement = 'none';\nALTER ROLE postgres PASSWORD :'pw';\n" "<new-password>" \
     | ssh deploy@<server> docker exec -i -u postgres platform-db psql -X -q -v ON_ERROR_STOP=1 -d postgres
   ```

4. If you also want the container's environment to hold the new value, reboot `platform-db` from `platform/` in a quiet hour.

   ```sh
   export KAMAL_REGISTRY_PASSWORD="$(gh auth token)"
   infisical run --env=prod --projectId=<id of project slipway-platform> -- kamal accessory reboot db -d <server>
   kamal registry logout -d <server>
   ```

### Authenticated Origin Pulls certificate (`TF_VAR_origin_pull_certificate`)

Leave `TF_VAR_origin_pull_certificate` unset unless your origin verifies client certificates. Cloudflare sends expiry notices 30 and 14 days before a zone-level certificate expires.

1. Generate or obtain the new client certificate and private key in PEM format.
2. Encode them as JSON with `certificate` and `private_key` fields.
3. Update `TF_VAR_origin_pull_certificate` in both `slipway-infra-apply` and `slipway-infra-plan` in Infisical. If `slipway-infra-plan` lacks the value, a plan treats it as null and plans to remove the resource.
4. Stop and ask the owner before applying live account changes. Run the `infra` workflow with `mode` set to `plan`, review the diff, then run `apply`.
5. Delete the old private key from your machine after the apply succeeds.

### Leaked Healthchecks.io ping URLs

Rotate `HC_PING_URL`, `HC_DRILL_URL` or `HC_DRIFT_URL` only after a leak. Someone with a ping URL can send fake green pings or trigger false alerts.

WARNING: Rebooting a backup accessory is a change on a live server. Stop and ask the owner first.

1. In Healthchecks.io, create a new check with the same period, grace time and alert channels.
2. Update the leaked URL in Infisical. Change `HC_PING_URL` or `HC_DRILL_URL` in `<app>`, or `HC_DRIFT_URL` in `slipway-infra-plan`. The ping URLs of the backup of a self-hosted Infisical itself are not in Infisical. Update those in your password manager.
3. Apply the new URL and confirm the new check gets a ping:
   - For `HC_PING_URL`: reboot `<app>-backup` (as in [A database password](#a-database-password), step 5) or `infisical-backup` from `infisical/`. Then run a manual backup and confirm the new check gets the ping.
   - For `HC_DRILL_URL`: reboot `<app>-backup` or `infisical-backup` first, because the container reads both URLs from its env at boot. Then run the app's `restore-drill` workflow, or the manual Infisical drill ([self-hosted-infisical.md](self-hosted-infisical.md#drill-the-infisical-backup)). Confirm the new check gets the ping.
   - For `HC_DRIFT_URL`: wait for the next scheduled nightly drift run and confirm the new check gets the ping. The infra caller template runs drift on a schedule only, not in a manual run.
4. Delete the leaked check in Healthchecks.io only after the new check gets a ping.
