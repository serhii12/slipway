# Slipway

Slipway is a shared deploy kit for small web apps on one Hetzner server behind Cloudflare. Every service repo calls its reusable workflows. A commit becomes a verified, backed-up service with no deploy panel and no long-lived secret in GitHub.

Each app lives in its own GitHub repo. Every trust rule names one repo by its immutable IDs, so a monorepo would put every app behind the same trust. Slipway does not support a monorepo of apps.

Each server runs one shared Postgres 18.7 and one OpenTelemetry collector for the apps on it. Each app has its own database, its own 3 roles, its own backup container, R2 bucket and age key. [docs/design.md](docs/design.md#one-postgres-per-server) tells what that isolates and what it does not.

Each deploy does these steps:

1. Build the image once, tagged with the full commit SHA. A later run of the same commit reuses the image if its provenance verifies.
2. Run that exact image against an empty Postgres. It must answer 200 on `/up` and report the SHA on `/version.json`.
3. Push the tested image to GHCR.
4. Write an SBOM of the pushed digest. Sign build provenance and the SBOM as GitHub artifact attestations.
5. Verify the provenance of that digest. A failed check stops the deploy.
6. Install Kamal from a lockfile with checksums.
7. Join the tailnet and read the app secrets, both with GitHub OIDC.
8. Run `kamal deploy` with that SHA. Its pre-deploy hook migrates the database as the owner role. kamal-proxy moves traffic only after `/up` answers 200.
9. Remove the secrets from the job, then poll the public `/version.json` until it reports the SHA.

[docs/design.md](docs/design.md) gives the reason for each rule, with public sources.

Status: the workflows, the infrastructure code and the backup scripts pass lint, validation and tests. The whole chain has not yet run on a real server. See [What is not verified yet](#what-is-not-verified-yet).

## What is in this repo

| Path | What it is |
|---|---|
| `.github/workflows/deploy.yml` | Reusable deploy workflow |
| `.github/workflows/rollback.yml` | Reusable guarded rollback workflow |
| `.github/workflows/restore-drill.yml` | Reusable monthly restore drill |
| `.github/workflows/infra.yml` | Reusable OpenTofu plan, apply and drift check |
| `.github/workflows/backup-image.yml` | Builds, tests and publishes the backup image |
| `images/backup/` | Backup image: nightly `pg_dump`, age, rclone to R2, receipt, drill |
| `kamal/` | The Kamal version and its locked gems with checksums |
| `infra/modules/` | OpenTofu modules: server, tailnet, DNS and TLS, R2 backups, GitHub rules |
| `infra/envs/prod/` | Example environment that uses every module |
| `templates/service/` | Files to copy into a service repo |
| `templates/platform/` | The shared Postgres and collector of each server, for your private infra repo |
| `templates/infisical/` | A self-hosted Infisical, for your private infra repo |
| `templates/infra-repo/` | Workflow for your private infra repo |
| `scripts/app-database.sh` | Makes or updates one app's database and roles on the shared Postgres |
| `scripts/plan-guard.sh` | Refuses an infra plan that harms a server or a backup without a named manual run |
| `scripts/pin-slipway.sh` | Pins a service repo or infra repo to one Slipway commit |
| `scripts/rollback-guard.sh`, `scripts/rollback-rules.pl` | Refuses a rollback across a migration that can break the old code |
| `scripts/check-pins.sh` | Fails when two copies of a pinned image, tool or action differ |
| `scripts/refresh-cloudflare-ips.sh` | Refreshes the Cloudflare IP list for the firewall |
| `skills/` | Read-only agent skills: preflight, diagnose, release-check, restore-drill, maintenance |
| `docs/` | Design, restore, host replacement, retiring an app, secret rotation and self-hosted Infisical |

## Who can do what

Each trust boundary has its own credentials. No service repo holds a credential of another app or of the platform.

| Identity | Trusted for | Can read or do |
|---|---|---|
| `<app>` deploy, in Infisical | the app repo on `main`, in a Slipway workflow | Infisical project `<app>` only |
| `<app>` drill, in Infisical | the app repo on `main`, in `restore-drill.yml` | Infisical project `<app>-drill` only, which holds the app's age key |
| `tag:ci-<app>`, in Tailscale | the app repo on `main`, in a Slipway workflow | Tailscale SSH as `deploy` on the app's own server only |
| `<app>` R2 token | the app's backup accessory | objects in the bucket `<prefix>-<app>` only. It cannot change or remove the bucket lock. |
| infra plan, in Infisical and Tailscale | any ref of the infra repo, pull requests too | read-only provider tokens, read-only state access |
| infra apply, in Infisical and Tailscale | the infra repo in the GitHub environment `infra-apply`, which admits `main` only | write tokens, the only R2 token that can edit a bucket lock |
| `<db>_owner`, in Postgres | the pre-deploy hook of the app | own the app's database and schema, run migrations |
| `<db>_app`, in Postgres | the app container | read and write rows of the app's own database. No DDL, no `BYPASSRLS`. |
| `<db>_backup`, in Postgres | the app's backup container | read the app's own database |
| the Postgres superuser | a person, with `docker exec -u postgres platform-db` on the server | every database on that server. It cannot log in over the network. |

No Postgres role of one app can log in to the database of another app. `<db>` is the app name with dashes changed to underscores. An app name must not end in `-app`, `-owner` or `-backup`. Those endings would give two apps the same role name. With the default Tailscale tags, the names `infra` and `infra-plan` are taken too.

The `deploy` user is in the `docker` group, which is root on that server. Through it, an app's CI can reach every container on its server, the shared Postgres included. Thus apps that must not reach each other need separate servers. See [docs/design.md](docs/design.md).

## Values that you set

Slipway hardcodes no account. You set these values.

| Value | Where you set it |
|---|---|
| GHCR owner | Taken from the repo owner at run time. Images are `ghcr.io/<owner>/<app>` and `ghcr.io/<owner>/<slipway repo>-backup`. |
| App name | Input `app` of the deploy, rollback and drill workflows. Give all three the same name. It must equal `service` in `config/deploy.yml`, and `image` there must be `<owner>/<app>` in lowercase. The deploy stops otherwise. The rollback and the drill do not check it. |
| App folder, public URL | Inputs `app_dir` and `app_url` of the deploy and rollback workflows |
| Server of the drill | Input `host` of the drill workflow |
| Infisical environment | Input `environment`, default `prod` |
| Infisical URL | Input `infisical_url`, then the GitHub variable `INFISICAL_API_URL`, then `https://app.infisical.com`. Set the variable in each repo for a self-hosted Infisical. |
| Provenance and SBOM | Input `attest`, default `true`. A private repo on GitHub Free, Pro or Team sets `false`. Then every run builds the image again. |
| Commit to deploy | Input `sha` of the deploy workflow: a full 40-character SHA on the default branch. Empty means the commit that CI tested, or the commit of the run. |
| First deploy | Input `first_deploy`, default `false`. Set it only in a manual run, for the first deploy of an app, its first deploy onto a replaced server, or the deploy at the end of a restore. |
| Limits of the drill's scratch Postgres | Inputs `scratch_memory`, default `512m`, and `scratch_cpus`, default `1`, of the drill workflow |
| Migrations folder, rollback host | Inputs `migrations_dir` and `host` of the rollback workflow |
| `TS_CLIENT_ID`, `TS_AUDIENCE` | GitHub variables in each service repo. The infra outputs `ts_client_ids` and `ts_audiences` give them per app. |
| `INFISICAL_IDENTITY_ID`, `INFISICAL_PROJECT` | GitHub variables in each service repo: the app's deploy identity and project |
| `INFISICAL_DRILL_IDENTITY_ID`, `INFISICAL_DRILL_PROJECT` | GitHub variables in each service repo: the app's drill identity and project |
| `INFISICAL_PLAN_IDENTITY_ID`, `INFISICAL_PLAN_PROJECT`, `INFISICAL_APPLY_IDENTITY_ID`, `INFISICAL_APPLY_PROJECT` | GitHub variables in the infra repo |
| `TS_INFRA_PLAN_CLIENT_ID`, `TS_INFRA_PLAN_AUDIENCE`, `TS_INFRA_CLIENT_ID`, `TS_INFRA_AUDIENCE` | GitHub variables in the infra repo |
| Servers, types, locations | `servers` in `terraform.tfvars` |
| Delete and rebuild protection of a server | `delete_protection` of the server in `servers`, default `true`. Set `false` only to replace or remove it. |
| Server to unlock, resize, replace or delete | Inputs `unlock_server`, `resize_server`, `replace_server` and `destroy_server` of a manual infra run on the default branch. Set at most one. Unlock a server before you replace or delete it. See [docs/host-replacement.md](docs/host-replacement.md). |
| `HC_DRIFT_URL` | Optional. A Healthchecks.io ping URL in the Infisical project `slipway-infra-plan`. The nightly drift job pings it. |
| Self-hosted Infisical server | `infisical_server` in `terraform.tfvars`. Empty means Infisical Cloud. |
| Shared Postgres and collector of each server | `platform/config/deploy.yml` and `platform/config/deploy.<server>.yml` in the infra repo, from `templates/platform/` |
| Apps, host names, servers, repo IDs | `apps` in `apps.auto.tfvars.json` |
| CI access of an app | `ci_enabled` of the app in `apps.auto.tfvars.json`, default `true`. `false` removes its Tailscale identity and keeps its DNS record and bucket. |
| Slipway repo | `slipway_repo` in `terraform.tfvars` |
| Zone ID, backup account ID, bucket prefix | `terraform.tfvars` |
| WAF ruleset, rate limit | `waf_managed_ruleset` and `rate_limit` in `terraform.tfvars`. The defaults fit the Cloudflare Free plan. |
| Authenticated Origin Pulls certificate | `TF_VAR_origin_pull_certificate`. Leave it unset until the origin verifies it. See [docs/design.md](docs/design.md). |
| Tailscale tags | `tailscale_tags` in `terraform.tfvars`. Each tag starts with `tag:`, and no two are the same. |
| State bucket and endpoint | `backend.hcl` |
| Kamal service, host, bucket, age public key, migrations table | `config/deploy.yml` from `templates/service/` |
| Migrate command | `migrate_command` in `.kamal/hooks/pre-deploy` from `templates/service/` |

## Find the OIDC subject of a repo

GitHub gives repos created after 15 July 2026 an OIDC subject that holds the owner ID and the repo ID. The names can change, but the IDs cannot. Every trust rule in Slipway uses this form.

1. Read the IDs of the repo:

   ```sh
   gh api repos/OWNER/REPO --jq '"\(.owner.login)@\(.owner.id)/\(.name)@\(.id)"'
   ```

   It prints `OWNER@OWNER_ID/REPO@REPO_ID`. The `repo` field of each app in `apps.auto.tfvars.json` takes this value.

2. Compare it with the prefix that GitHub reports. Infisical's GitHub guide reads it from the field `sub_claim_prefix` of this call:

   ```sh
   gh api repos/OWNER/REPO/actions/oidc/customization/sub
   ```

3. Use these subjects:

   | Job | Subject |
   |---|---|
   | Service repo on `main` | `repo:OWNER@OWNER_ID/REPO@REPO_ID:ref:refs/heads/main` |
   | Infra apply | `repo:OWNER@OWNER_ID/INFRA@INFRA_ID:environment:infra-apply` |
   | Infra plan and drift | `repo:OWNER@OWNER_ID/INFRA@INFRA_ID:*` |

A repo created before 15 July 2026 keeps the old form `repo:OWNER/REPO:...` until you opt in. Opt in with `use_immutable_subject` on `PUT /repos/OWNER/REPO/actions/oidc/customization/sub`, or in the repo's OIDC settings.

Only the plan subject has a wildcard, and only after the repo ID. The plan identities hold read-only tokens, and pull requests must use them.

## Set up the platform once

Do these steps once per platform. `scripts/pin-slipway.sh` and `scripts/check-pins.sh` need bash 4 or newer. On macOS, run `brew install bash`. The infra code needs OpenTofu 1.12 or newer. The infra workflow installs its own. Keep the filled-in infra files in a private repo. Account IDs are not secrets, but they map your setup.

1. Create two Cloudflare accounts: one serves traffic, one holds backups and OpenTofu state.
2. Create a Hetzner project for production only.
3. Fork or create the Slipway repo as a public repo. Service repos check out its Kamal lockfile with their own token, and servers pull its backup image without a login.
4. Run the `backup-image` workflow on `main` of the Slipway repo. GHCR makes a new package private, and the repo's visibility does not carry over. Open the package `<slipway repo>-backup`, then set its visibility to Public.
5. Create a private infra repo. In its settings, create the environment `infra-apply`. Set its deployment branches to `main` only.
6. Read the IDs of the infra repo as in [Find the OIDC subject of a repo](#find-the-oidc-subject-of-a-repo).
7. In the backup account, create an R2 bucket for OpenTofu state. Create two R2 API tokens for that bucket only: one with Object Read & Write, one with Object Read only.
8. Create the provider tokens for apply:
   - Hetzner: a Read & Write API token in the production project.
   - Cloudflare, on the traffic zone: DNS Write, Zone Settings Write, Zone WAF Write and SSL and Certificates Write.
   - Cloudflare, on the backup account: Workers R2 Storage Write. OpenTofu creates the backup buckets, their locks and their lifecycle rules with it. Put both Cloudflare groups in one token.
   - GitHub, only if OpenTofu manages repo rules: a fine-grained token with Administration read and write on the service repos.
9. Create the same tokens for plan with read access only. Use a Hetzner Read token and the Cloudflare groups above with Read. The GitHub token gets Administration read-only.
10. In Infisical, create the project `slipway-infra-apply` with the environment `prod`. At `/`, add `HCLOUD_TOKEN`, `CLOUDFLARE_API_TOKEN`, `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` (the Object Read & Write state token), `TF_VAR_state_passphrase` (at least 16 characters) and `GITHUB_ADMIN_TOKEN`.
11. Create the project `slipway-infra-plan` with the environment `prod`. At `/`, add the read-only tokens with the same names, the same `TF_VAR_state_passphrase`, and `GITHUB_READ_TOKEN`. To hear about drift, create a daily check in Healthchecks.io and add its ping URL as `HC_DRIFT_URL`.
12. Create the Infisical machine identity `infra-apply` with OIDC auth. Set the discovery URL and the issuer to `https://token.actions.githubusercontent.com`. Set the subject to the infra apply subject and the audience to `https://github.com/OWNER`. Add the claim `job_workflow_ref` with the value `OWNER/slipway/.github/workflows/infra.yml@*`. Add it to the project `slipway-infra-apply` with the role Viewer, and to no other project.
13. Create the identity `infra-plan` in the same way, with the infra plan subject. Add it to the project `slipway-infra-plan` with the role Viewer, and to no other project.
14. In the infra repo, set the variables `INFISICAL_APPLY_IDENTITY_ID`, `INFISICAL_APPLY_PROJECT`, `INFISICAL_PLAN_IDENTITY_ID` and `INFISICAL_PLAN_PROJECT`.
15. In the Tailscale policy file, add `"tag:slipway-infra": ["autogroup:admin"]` to `tagOwners`. The infra identity carries this tag, and it owns the server and CI tags.
16. In Tailscale, create the federated identity `infra-apply` for the issuer `https://token.actions.githubusercontent.com`. Set the infra apply subject. Give it the scopes `policy_file`, `auth_keys` and `federated_keys`, and the tag `tag:slipway-infra`. Put its client ID and audience in the infra repo variables `TS_INFRA_CLIENT_ID` and `TS_INFRA_AUDIENCE`.
17. Create the federated identity `infra-plan` with the infra plan subject and the scope `all:read`. Put its client ID and audience in `TS_INFRA_PLAN_CLIENT_ID` and `TS_INFRA_PLAN_AUDIENCE`.
18. Copy `infra/envs/prod/`, `templates/infra-repo/.github/` and `scripts/refresh-cloudflare-ips.sh` into the infra repo. Commit `infra/envs/prod/.terraform.lock.hcl` with them. The workflow never changes that file, and it stops when the file is missing. After you change a provider version, run `tofu init -upgrade -backend=false`, then `tofu providers lock -platform=linux_amd64`, and commit the file.
19. In the copied `main.tf`, change each module `source = "../../modules/<name>"` to `source = "git::https://github.com/<owner>/slipway.git//infra/modules/<name>?ref=<full-sha>"`.
20. Copy `backend.hcl.example`, `terraform.tfvars.example` and `apps.auto.tfvars.json.example` to the same names without `.example`. Fill in every `<...>` value.
21. In the infra repo, run `scripts/pin-slipway.sh --write <tag or SHA>` from a Slipway checkout. Pass the infra repo folder as the last argument.
22. For the first apply only, set `overwrite_existing_tailnet_policy = true`. Merge to `main`. The infra workflow applies. Set it back to `false`.
23. In Cloudflare, create an Origin CA certificate for your zone. Keep the certificate and key for each app's Infisical project.
24. In Infisical, create the project `slipway-platform` with the environment `prod`. At `/`, add `POSTGRES_PASSWORD` (`openssl rand -hex 32`), `OTEL_BACKEND_USER` and `OTEL_BACKEND_TOKEN`. Add no machine identity to it. Only people read it.
25. Copy `templates/platform/` into the infra repo as `platform/`. Replace `<owner>`. Set `OTEL_BACKEND_ENDPOINT`. For each server, copy `config/deploy.prod-1.yml` to `config/deploy.<server>.yml` and set the host. If the server has less than 16 GB of memory, change the Postgres settings and limits as the table in [docs/design.md](docs/design.md#how-many-apps-fit-on-one-server) shows.
26. For each server, from `platform/` on a machine on the tailnet, boot the shared Postgres and the collector:

    ```sh
    export KAMAL_REGISTRY_PASSWORD="$(gh auth token)"
    infisical run --env=prod --projectId=<id of project slipway-platform> -- kamal accessory boot all -d <server>
    kamal registry logout -d <server>
    ```

Infisical Free allows 5 identities, and human users count. Slipway needs 2 for the infra repo and 2 for each app. So Free holds you and one app. Before you add the second app, move to a self-hosted Infisical with [docs/self-hosted-infisical.md](docs/self-hosted-infisical.md). On Infisical Pro, every identity costs $20 to $23 a month.

## Adopt Slipway in a new service

Do these steps for each new app, in its own repo. The repo needs its own workflow with the name `ci` that runs on each push to the default branch. The templates ship none, because only you know the tests of your app. The deploy waits for it. The app must already serve `GET /up` and `GET /version.json` and accept `ARG GIT_SHA` in its Dockerfile. The image must have a command that applies every pending migration and exits. The pre-deploy hook runs it as the owner role.

On the server, the app must not migrate at start. Its role `<db>_app` has no DDL rights. A start that runs DDL stops with `permission denied for schema public`, and the deploy fails after about two minutes. Only a deploy runs the pre-deploy hook. `kamal app boot` does not, so a restore ends with a deploy too.

The CI smoke test runs no hook. It starts the image as a superuser on an empty database, with only `DATABASE_URL` and `PORT` set. If your `/up` needs the schema, the start command may apply pending migrations there. When nothing is pending, it must run no DDL, not even `CREATE TABLE IF NOT EXISTS`.

1. Copy `templates/service/.github/`, `templates/service/config/deploy.yml`, `templates/service/.kamal/secrets` and `templates/service/.kamal/hooks/pre-deploy` into the service repo. Keep the hook executable.
2. Replace every `<...>` value in those files. Use a `service` name that no other app on the server uses. Write it as plain text, and give the `app` input of each workflow the same name. Set `MIGRATIONS_TABLE` and `MIGRATIONS_COLUMN` for your migration tool. The template lists common tools. Set `migrate_command` in the hook.
3. Keep the `permissions` block of each job in the copied workflows. A called workflow gets no more permissions than its caller grants. If the repo is private and not on GitHub Enterprise Cloud, set `attest: false`, because GitHub does not support attestations there.
4. Read the IDs of the service repo as in [Find the OIDC subject of a repo](#find-the-oidc-subject-of-a-repo).
5. Add the app to `apps.auto.tfvars.json` in the infra repo, with its `repo` value. Merge. The infra workflow creates the DNS record, the bucket `<prefix>-<app>` with its lock, the tag `tag:ci-<app>` and the app's Tailscale identity. The apply log ends with the outputs `ts_client_ids`, `ts_audiences` and `backup_buckets`.
6. In the backup account, create an R2 API token with Object Read & Write for the bucket `<prefix>-<app>` only.
7. Create an age key pair for this app only: `age-keygen -o <app>-backup.txt`. The public key goes into `AGE_RECIPIENT` in `config/deploy.yml`.
8. In Infisical, create the project `<app>` with the environment `prod`. At `/`, add `CLOUDFLARE_ORIGIN_CERT`, `CLOUDFLARE_ORIGIN_KEY`, `RCLONE_CONFIG_R2_ACCESS_KEY_ID`, `RCLONE_CONFIG_R2_SECRET_ACCESS_KEY` (the token of step 6), `HC_PING_URL` and `HC_DRILL_URL`. Add the three database URLs, each with its own `openssl rand -hex 32` password. `<db>` is the app name with dashes changed to underscores.

   | Secret | Value |
   |---|---|
   | `DATABASE_URL` | `postgres://<db>_app:<password>@platform-db:5432/<db>?sslmode=require` |
   | `MIGRATE_DATABASE_URL` | `postgres://<db>_owner:<password>@platform-db:5432/<db>?sslmode=require` |
   | `BACKUP_DATABASE_URL` | `postgres://<db>_backup:<password>@platform-db:5432/<db>?sslmode=require` |

   If the app uses node-postgres (`pg`), end `DATABASE_URL` and `MIGRATE_DATABASE_URL` with `?uselibpqcompat=true&sslmode=require`. Without the first parameter, node-postgres checks the certificate and fails with `self-signed certificate`. CI does not show this fault, because the smoke test uses `sslmode=disable`. Leave `BACKUP_DATABASE_URL` as it is. `pg_dump` refuses that parameter.

9. Create the project `<app>-drill` with the environment `prod`. At `/`, add `AGE_IDENTITY`, the secret key line of step 7. Delete `<app>-backup.txt`.
10. Create the machine identity `<app>-deploy` with OIDC auth, as in platform step 12. Set the subject to `repo:OWNER@OWNER_ID/REPO@REPO_ID:ref:refs/heads/main` and the claim `job_workflow_ref` to `OWNER/slipway/.github/workflows/*@*`. Add it to the project `<app>` with the role Viewer, and to no other project.
11. Create the identity `<app>-drill` with the same subject and the claim `job_workflow_ref` set to `OWNER/slipway/.github/workflows/restore-drill.yml@*`. Add it to the project `<app>-drill` with the role Viewer, and to no other project.
12. In Healthchecks.io, create two checks: a daily backup check and a monthly drill check. Put their ping URLs in step 8.
13. In the service repo, set the GitHub variables `TS_CLIENT_ID` and `TS_AUDIENCE` (from step 5), `INFISICAL_IDENTITY_ID`, `INFISICAL_PROJECT`, `INFISICAL_DRILL_IDENTITY_ID` and `INFISICAL_DRILL_PROJECT`. Add no Actions secrets.
14. From a Slipway checkout, run `scripts/pin-slipway.sh <tag or SHA> <service repo>`. Read the diff. A SHA must be a commit on the default branch of the Slipway repo. `--allow-unmerged` skips that check. Use it only for a commit that you reviewed.
15. Run it again with `--write`.
16. From a Slipway checkout, on a machine on the tailnet, make the app's database and roles on the server's shared Postgres. The script reads the three URLs and sends the SQL on stdin. It sets a `statement_timeout` of 60 seconds and an `idle_in_transaction_session_timeout` of 5 minutes on `<db>_app` only. Change them with `--statement-timeout` and `--idle-in-transaction-timeout`. A second run changes only the passwords, the two timeouts and the connection limit. Pass the same flags on every run, because each run sets all three.

    ```sh
    DOCKER_HOST=ssh://deploy@<server> infisical run --env=prod --projectId=<id of project <app>> -- scripts/app-database.sh <app>
    ```

17. From the service repo, boot the backup accessory once with Kamal 2.13.0. Kamal logs in to GHCR on the server before each boot, so it needs a token with `read:packages`. Log out after the boot, so that no long-lived token stays on the server. If the app comes back after a retirement, do not boot. Follow [docs/retire-an-app.md](docs/retire-an-app.md#bring-an-app-back-under-the-same-name).

    ```sh
    gh auth refresh -s read:packages
    export KAMAL_REGISTRY_PASSWORD="$(gh auth token)"
    infisical run --env=prod --projectId=<id of project <app>> -- kamal accessory boot backup
    kamal registry logout
    ```

18. Merge to `main`. Your `ci` workflow runs, then the deploy workflow. This deploy stops, because it cannot read a live SHA yet.
19. Copy the full SHA of the commit that passed `ci`. Open Actions, then the `deploy` workflow. Run it on `main` with `sha` set to that SHA and `first_deploy` set to `true`. An empty `sha` means the newest commit, which `ci` may not have tested. Never edit the `first_deploy` line in `deploy.yml`. It passes on the input of a manual run, and [docs/host-replacement.md](docs/host-replacement.md) needs that input.
20. Run the `release-check` skill. The release counts only when `/version.json` shows the SHA and `/up` returns 200.
21. Run the restore-drill workflow by hand after the first nightly backup.
22. In UptimeRobot, add a check on `https://<app host>/up` every 5 minutes.

## Day-two operations

- Roll back: run the `rollback` workflow in the service repo on `main`, with the last good SHA and the app name as confirmation. It refuses to cross a migration that can break the old code. The guard is a best-effort reader of common migration forms, not a SQL parser. It can miss a rule and it can refuse a harmless file. The owner decides. It does not read SQL that a `DO` block or a function builds from parts, and it does not see a rule that a domain type carries. A foreign key from a new table can block a delete of the parent row or a change of the referenced key, depending on its actions. `ON DELETE CASCADE` deletes the child rows instead. See [docs/design.md](docs/design.md#schema-changes-ship-in-two-releases).
- Restore a database: [docs/restore.md](docs/restore.md).
- Replace, resize or remove a server: [docs/host-replacement.md](docs/host-replacement.md). Each needs a manual infra run that names the server. A replacement or a delete needs an unlock run first. Change one server at a time.
- Cut off an app's CI, or retire an app: [docs/retire-an-app.md](docs/retire-an-app.md). The backups stay.
- Rotate a secret: [docs/secret-rotation.md](docs/secret-rotation.md).
- Run a backup by hand: `docker exec -e BACKUP_JITTER_SECONDS=0 <app>-backup /backup.sh`. Without the setting, the run first waits for the nightly start delay of that app, up to 30 minutes.
- Upgrade the shared Postgres to a new minor: change the digest in `platform/config/deploy.yml`, then `kamal accessory reboot db -d <server>`. Every app on that server loses its database for the restart. Pick a quiet hour.
- Upgrade Slipway: read [CHANGELOG.md](CHANGELOG.md), then run `scripts/pin-slipway.sh` with the new tag. It does not update the files that you copied. It moves every pin, checks that the backup image exists and, when `gh` is installed and signed in, verifies its provenance.
- After a Kamal upgrade: run `kamal proxy reboot` once per server.

## What is not verified yet

[tests/e2e](tests/e2e/README.md) runs the kit on one machine with local stand-ins for the accounts. These items need a live run on a throwaway server.

- `kamal deploy --skip-push --version=<sha>` with both flags together.
- The server pulling from GHCR with the job's `GITHUB_TOKEN`.
- Kamal over Tailscale SSH. Kamal 2.13.0 logged in with the `none` method to a local OpenSSH server, which is the method that Tailscale SSH uses. A real tailnet was not tested.
- The immutable OIDC subjects for `pull_request` and `environment` jobs. GitHub documents only the branch form. Slipway assumes the same prefix.
- The Infisical and Tailscale claim rules on `job_workflow_ref`.
- The tailnet policy `tests` and `sshTests` blocks at plan time. The module tests check the policy with a mock provider only.
- The infra plan with read-only tokens and `-lock=false` on the R2 state bucket.
- Multi-line PEM values through `.kamal/secrets`.
- The backup container name `<app>-backup` that the drill and the rollback use.
- The OpenTofu S3 lockfile on R2.
- Healthchecks.io and UptimeRobot traffic through the Cloudflare-only firewall.
- `actions/attest` and `gh attestation verify` on a real deploy, including the `job.workflow_*` values in `toJSON(job)` inside a reusable workflow.
- The registry lookup of the deploy workflow on GHCR, most of all its answer for a package that does not exist yet. `tests/deploy-image.sh` uses a local registry.
- The reuse of a verified image in a second run of the same commit.
- The deploy path on amd64. The local pass ran on arm64.
- Syft reading a private GHCR image with the credentials from `docker login`.
- The WAF and rate-limit rulesets on a real Free zone, where Cloudflare may already have a managed WAF ruleset.
- Zone-level Authenticated Origin Pulls. No Slipway origin verifies the certificate yet.
- `kamal accessory boot all -d <server>` for the platform service, which has accessories and no app role. `tests/e2e` booted it with Kamal 2.13.0 on a local machine. A live server is still untested.
- The pre-deploy hook on a live server. `tests/e2e` ran it in a deploy with Kamal 2.13.0 on a local machine. The hook has since moved to `kamal config`, and that part ran with a stand-in for Docker only.
- `samenet` in `pg_hba.conf` on the `kamal` network of a real server. The tests use a user-defined Docker network.
- The migration container with `--memory` and `--tmpfs /tmp` on a real deploy. The cap is 512 MB by default.
- The backup start delay on a real server. The tests fake `sleep`.
- The default-branch check of `scripts/pin-slipway.sh` against GitHub. The tests use local repos.
- The 60-second `statement_timeout` under a real app. A request that needs a longer query fails until you raise the flag.
- A self-hosted Infisical with `tailscale serve`, the Infisical action and OIDC auth over the tailnet.
- A restore of a self-hosted Infisical onto a new server, with Kamal, R2 and `tailscale serve`.
- The infra plan identity with the `auth_keys` scope and `tag:ci-infra-plan`, for a self-hosted Infisical.
- The plan guard on a plan of real infrastructure, and its checkout through `job.workflow_*` in the infra workflow. The tests use small plan documents and mock providers.
- The four server inputs, the failed apply after the merge, and the job summary of a named run, and the warning and job summary on a pull request.
- Hetzner refusing to delete a protected server through the provider. The plan guard stops such a plan before the apply.
- A replacement that stops after the delete, and the second run that finishes it.
- A resize in place: the power cut, if the server powers on again, the bigger disk, and Postgres and the apps coming back.
- Removing a server while its device is still on the tailnet with its tag.
- Forgetting a real R2 bucket, its lock and its lifecycle rule, and importing the bucket again.
- `ci_enabled: false` on a real tailnet, and if a session that is already open ends with it.
- Steps 9 and 13 of [docs/restore.md](docs/restore.md) on GitHub: Actions off and on again, and the list of runs while Actions is off.
- Every step in [docs/retire-an-app.md](docs/retire-an-app.md).
- `tofu init -lockfile=readonly` with all four providers on a GitHub runner. It passed on macOS.
- The blanked job env in the infra workflow, and the drift ping.
- The tailnet policy test that denies servers the self-hosted Infisical.
- cloud-init on a real server with the `json-file` log driver and `tailscale set --auto-update`.
- The new operator key in `authorized_keys` of an existing server.

## Contributing and security

Read [CONTRIBUTING.md](CONTRIBUTING.md). [CHANGELOG.md](CHANGELOG.md) lists what each change means for a repo that moves its pin. Report a vulnerability as [SECURITY.md](SECURITY.md) describes.

## License

Apache License 2.0. See [LICENSE](LICENSE).
