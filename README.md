# Slipway

Slipway is a shared deploy kit for small web apps on one Hetzner server behind Cloudflare. Every service repo calls its reusable workflows. With `attest: true` (the default), a commit becomes a verified, backed-up app with no deploy panel and no long-lived secret in GitHub. With `attest: false`, it skips image signing and verification.

Each app lives in its own GitHub repo. Every caller repo trust rule names one repo by its immutable IDs, so a monorepo would put every app behind the same trust. Slipway does not support a monorepo of apps. The `job_workflow_ref` claim still names the Slipway repo by owner and name.

Each server runs one shared Postgres 18 and one OpenTelemetry collector for the apps on it. Each app has its own database, its own 3 roles, its own backup container, R2 bucket and age key. [docs/design.md](docs/design.md#one-postgres-per-server) tells what that isolates and what it does not.

Each deploy does these steps:

1. Build the image once, tagged with the full commit SHA. With `attest: true`, a later run of the same commit reuses the image if its provenance verifies. With `attest: false`, every run builds again.
2. Run that exact image against an empty Postgres. It must answer 200 on `/up` and report the SHA on `/version.json`.
3. Push the tested image to GHCR.
4. With `attest: true`, write an SBOM of the pushed digest. Sign build provenance and the SBOM as GitHub artifact attestations.
5. With `attest: true`, verify the provenance of that digest. A failed check stops the deploy.
6. Install Kamal from a lockfile with checksums.
7. Join the tailnet and read the app secrets, both with GitHub OIDC.
8. Run `kamal deploy` with that SHA. Its pre-deploy hook migrates the database as the owner role. kamal-proxy moves traffic only after `/up` answers with a 2xx. Answer exactly 200, because the checks in steps 2 and 9 accept nothing else.
9. Remove the secrets from the job. Then poll the public `/version.json` and `/up` until both answer 200 and `/version.json` reports the SHA.

```mermaid
flowchart TD
  CI["ci passes on a push to main"] --> BR
  MAN["Manual run on main, with a SHA or the newest commit"] --> BR
  BR{"Is the commit on the default branch?"}
  BR -- "no" --> STOP["Stop. Nothing is deployed"]
  BR -- "yes" --> LIVE{"What does the public /version.json say?"}
  LIVE -- "a newer commit" --> SKIP["Skip the deploy"]
  LIVE -- "a diverged commit, or 200 without a SHA" --> STOP
  LIVE -- "no 200" --> FD{"Is first_deploy true?"}
  FD -- "no" --> STOP
  FD -- "yes" --> REG
  LIVE -- "the same or an older commit" --> REG{"Is there an image of this commit in GHCR?"}
  REG -- "no, or attest is false" --> BUILD["Build once, tagged with the SHA"]
  REG -- "yes" --> PROV{"Do the provenance and the labels fit?"}
  PROV -- "no" --> STOP
  PROV -- "only the service label is missing" --> BUILD
  PROV -- "yes" --> SMOKE
  BUILD --> SMOKE["Smoke test on an empty Postgres: 200 on /up, and the SHA"]
  SMOKE --> PUSH["Push the image, if this run built it"]
  PUSH --> SIGN["With attest: sign what is missing, then verify it"]
  SIGN --> KAMAL["Install Kamal from the lockfile"]
  KAMAL --> TAIL["Join the tailnet with OIDC"]
  TAIL --> SEC["Fetch the app secrets with OIDC"]
  SEC --> CHECK["Check the kamal config and the digest of the tag"]
  CHECK --> MIG["kamal deploy: the pre-deploy hook migrates as the owner role"]
  MIG --> PROXY{"Does the new container answer 2xx on /up?"}
  PROXY -- "no" --> OLD["The job fails. An old container keeps the traffic"]
  PROXY -- "yes" --> SW["kamal-proxy moves the traffic. The job drops the secrets"]
  SW --> PUB["Poll /version.json and /up until both answer 200 and the SHA matches"]
```

Built and tested with local stand-ins. Not yet run on real accounts.

Limits: a manual run does not wait for `ci`. `first_deploy` helps only when `/version.json` gives no 200, and it skips only the comparison with the live commit. A step that fails before `kamal deploy` changes nothing on the server. A failed deploy can leave its migration applied. A failed public poll does not roll back.

[docs/design.md](docs/design.md) gives the reason for each rule, with public sources.

Status: the workflows, the infrastructure code and the backup scripts pass lint, validation and tests. The whole chain has not yet run on a real server. See [What is not verified yet](#what-is-not-verified-yet).

## What works today

These tables show what the kit can do, what it cannot do and how far each part is tested. [What is not verified yet](#what-is-not-verified-yet) lists each item that needs a live run. For pictures, see the deploy above, [the server](#who-can-do-what) and [infra runs, backups and restores](#day-two-operations).

### Works and tested

The workflows of this repo run these tests on every pull request, except the last row. They use local containers, mock providers and small samples, not real accounts.

| What works | Test |
|---|---|
| Dump one app's database, encrypt it with age and store a receipt of the same snapshot, within the 128 MiB limit | [tests/backup-restore.sh](tests/backup-restore.sh) |
| Fail a drill when the receipt differs, the dump is old, its name does not fit or its migrations table is empty | [tests/backup-restore.sh](tests/backup-restore.sh) |
| Run one drill at a time on a server, and fail a drill that cannot clean up | [tests/restore-drill.sh](tests/restore-drill.sh) |
| Keep each Postgres role in its own app's database, over TLS only, with no superuser login over the network | [tests/backup-restore.sh](tests/backup-restore.sh) |
| Make an app's database and roles, rotate their passwords and refuse a wrong URL | [tests/backup-restore.sh](tests/backup-restore.sh), [tests/app-database.sh](tests/app-database.sh) |
| Build or reuse an image, and refuse one with a wrong label or digest. `gh` and Kamal are stand-ins. | [tests/deploy-image.sh](tests/deploy-image.sh) |
| Refuse a rollback across common forms of a migration that can break the old code | [tests/rollback-guard.sh](tests/rollback-guard.sh) |
| Refuse a plan that deletes a backup or weakens its lock, or that unlocks, resizes, replaces or deletes a server without the named run | [tests/plan-guard.sh](tests/plan-guard.sh) |
| Forget the bucket of a retired app, and delete neither the bucket nor its lock | [infra/modules/r2-backups/tests/retire.sh](infra/modules/r2-backups/tests/retire.sh) |
| Refuse a trust rule with a wildcard or without an ID, one repo for two apps, and an app on the Infisical server | [infra/modules/tailnet/tests/policy.tftest.hcl](infra/modules/tailnet/tests/policy.tftest.hcl) |
| Pin a service repo or infra repo to one Slipway commit on the default branch | [tests/pin-slipway.sh](tests/pin-slipway.sh) |
| Fill in the files of a new app, and refuse a bad name, a repo without IDs and a symlink. `gh` is a stand-in. | [tests/new-app.sh](tests/new-app.sh) |
| Deploy, roll back, back up, drill and restore on one local machine, with two apps. A person runs this. CI does not. | [tests/e2e/README.md](tests/e2e/README.md) |

### Built, never run on real accounts

| What is built | File |
|---|---|
| Make a Hetzner server with its firewall, Docker and Tailscale | [infra/modules/hetzner-server/main.tf](infra/modules/hetzner-server/main.tf) |
| Deploy with Kamal over Tailscale SSH, with no SSH key in CI | [.github/workflows/deploy.yml](.github/workflows/deploy.yml) |
| Trust GitHub OIDC by immutable repo IDs in Tailscale | [infra/modules/tailnet/main.tf](infra/modules/tailnet/main.tf) |
| Fetch the app secrets from Infisical with OIDC, and drop them after Kamal | [.github/workflows/deploy.yml](.github/workflows/deploy.yml) |
| Sign the provenance and the SBOM of an app image, and verify both before the deploy | [.github/workflows/deploy.yml](.github/workflows/deploy.yml) |
| Lock each dump in R2 for 35 days and delete it after 42 | [infra/modules/r2-backups/main.tf](infra/modules/r2-backups/main.tf) |
| Set Cloudflare DNS, Full (strict) TLS, managed WAF rules and one rate limit | [infra/modules/cloudflare-dns/main.tf](infra/modules/cloudflare-dns/main.tf) |
| Plan a pull request with read-only tokens, apply after the merge and check for drift every night | [.github/workflows/infra.yml](.github/workflows/infra.yml) |
| Unlock, resize, replace or delete a server in a named run | [docs/host-replacement.md](docs/host-replacement.md) |
| Run Infisical on a server of its own, and restore it | [docs/self-hosted-infisical.md](docs/self-hosted-infisical.md) |
| Cut off an app's CI, or retire the app | [docs/retire-an-app.md](docs/retire-an-app.md) |
| Send traces, metrics and logs to a real telemetry backend | [templates/platform/otel/collector.yaml](templates/platform/otel/collector.yaml) |

### Not possible by design

| What you cannot do | File |
|---|---|
| Protect an app from the CI of another app on the same server. The `deploy` user is root there through Docker. | [infra/modules/hetzner-server/cloud-init.yaml](infra/modules/hetzner-server/cloud-init.yaml) |
| Prove at the server that a request came through your own Cloudflare zone | [docs/design.md](docs/design.md#the-origin-cannot-check-the-pull-certificate) |
| Restore to any point in time, or restore a live database without downtime. Writes after the dump are lost. | [docs/restore.md](docs/restore.md) |
| Roll back the database, or roll back to an image that is no longer on the server | [.github/workflows/rollback.yml](.github/workflows/rollback.yml) |
| Sign images of a private repo on GitHub Free, Pro or Team | [docs/design.md](docs/design.md#every-image-has-a-signed-provenance-and-an-sbom) |
| Put two apps in one repo | [infra/modules/tailnet/variables.tf](infra/modules/tailnet/variables.tf) |
| Delete a backup bucket, its lock or its lifecycle rule through OpenTofu | [infra/modules/r2-backups/main.tf](infra/modules/r2-backups/main.tf) |
| Run the drill workflow for a self-hosted Infisical. A person runs that drill. | [docs/self-hosted-infisical.md](docs/self-hosted-infisical.md#restore-infisical) |
| Serve apps from two Cloudflare zones in one environment, unless you change its `main.tf` | [infra/envs/prod/main.tf](infra/envs/prod/main.tf) |
| Update the files that you copied from `templates/` with the pin script. It moves pins only. | [scripts/pin-slipway.sh](scripts/pin-slipway.sh) |
| See a change by hand, or more than one plan, in the plan guard | [scripts/plan-guard.sh](scripts/plan-guard.sh) |

### Out of scope

| What you bring or do yourself | File |
|---|---|
| The `ci` workflow and the tests of your app | [templates/service/.github/workflows/deploy.yml](templates/service/.github/workflows/deploy.yml) |
| The migrate command of your app | [templates/service/.kamal/hooks/pre-deploy](templates/service/.kamal/hooks/pre-deploy) |
| New tokens, passwords and age keys, and their rotation | [docs/secret-rotation.md](docs/secret-rotation.md) |
| The telemetry backend | [templates/platform/config/deploy.yml](templates/platform/config/deploy.yml) |
| A move of an app to another server | [docs/host-replacement.md](docs/host-replacement.md#remove-a-server) |
| The removal of a retired app's database, roles and containers | [docs/retire-an-app.md](docs/retire-an-app.md#retire-an-app-for-good) |
| Upgrades of Docker on a server | [infra/modules/hetzner-server/cloud-init.yaml](infra/modules/hetzner-server/cloud-init.yaml) |
| Upgrades to a new Postgres major | [.github/dependabot.yml](.github/dependabot.yml) |
| Upgrades of a self-hosted Infisical | [docs/self-hosted-infisical.md](docs/self-hosted-infisical.md#upgrades) |
| The approval of a deploy, rollback, restore, reboot, payment, data delete or live account change that an agent proposes | [AGENTS.md](AGENTS.md#stop-and-ask) |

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
| `scripts/new-app.sh` | Copies the service templates into a new app's repo, fills them in, pins them and prints the app's infra entry |
| `scripts/app-name.sh` | The rules for app names, which `new-app.sh` and `app-database.sh` share |
| `scripts/app-database.sh` | Makes or updates one app's database and roles on the shared Postgres |
| `scripts/plan-guard.sh` | Refuses an infra plan that harms a server or a backup without a named manual run |
| `scripts/output-summary.sh` | Formats OpenTofu apply outputs into a job summary table and JSON block for app repos |
| `scripts/pin-slipway.sh` | Pins a service repo or infra repo to one Slipway commit |
| `scripts/rollback-guard.sh`, `scripts/rollback-rules.pl` | Refuses a rollback across a migration that can break the old code |
| `scripts/check-pins.sh` | Fails when two copies of the Postgres image, Syft, OpenTofu or an action pin differ |
| `scripts/refresh-cloudflare-ips.sh` | Refreshes the Cloudflare IP list for the firewall |
| `skills/` | Read-only agent skills: preflight, diagnose, release-check, restore-drill, maintenance |
| `docs/` | Design, restore, host replacement, retiring an app, secret rotation and self-hosted Infisical |

## Who can do what

Each trust boundary has its own credentials. No service repo holds a credential of another app or of the platform.

| Identity | Trusted for | Can read or do |
|---|---|---|
| `<app>` deploy, in Infisical | the app repo on `main`, in `deploy.yml` or `rollback.yml` of Slipway | Infisical project `<app>` only |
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

```mermaid
flowchart TD
  USR["Visitor"] --> CF["Cloudflare: TLS, WAF, rate limit"]
  CF -- "TCP 80 and 443" --> FW["Hetzner firewall"]
  subgraph SRV["Server prod-1"]
    PX["kamal-proxy"] --> WA["App A"]
    PX --> WB["App B"]
    WA -- "database A only" --> DB[("platform-db")]
    WB -- "database B only" --> DB
    BA["Backup of app A"] -- "reads database A only" --> DB
    WA -- "OTLP" --> OT["platform-otel"]
    WB -- "OTLP" --> OT
  end
  FW --> PX
  CI["CI of app A"] -- "Tailscale SSH as deploy" --> SRV
  ADM["Admin"] -- "Tailscale SSH as deploy, or as root after a recent sign-in" --> SRV
  AGT["Coding agent"] --> DEV["Dev box"]
  AGT -. "denied" .-> SRV
  BA -- "encrypted dump" --> R2[("R2 bucket of app A")]
  OT -- "traces, metrics, logs" --> TEL["Telemetry backend"]
  CI -- "HTTPS 443" --> INF["Self-hosted Infisical, on a server of its own"]
  ADM -- "HTTPS 443" --> INF
  ICI["Infra CI"] -- "HTTPS 443" --> INF
  SRV -. "denied" .-> INF
```

Built and tested with local stand-ins. Not yet run on real accounts.

Limits: the arrows of the self-hosted Infisical exist only if you run one. App B has its own CI, backup and bucket too. The CI of app A can reach app B on this server, because `deploy` is root there through Docker. The firewall also opens UDP 41641 to everyone by default, for direct Tailscale paths. Only tests with mock providers cover Cloudflare, the firewall and the Tailscale policy.

## Values that you set

Slipway hardcodes no account in its workflows, templates or infra code. You set these values.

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
| `INFISICAL_IDENTITY_ID`, `INFISICAL_PROJECT` | GitHub variables in each service repo: the ID of the app's deploy identity and the slug of its project. The slug does not have to equal the app name. |
| `INFISICAL_DRILL_IDENTITY_ID`, `INFISICAL_DRILL_PROJECT` | GitHub variables in each service repo: the ID of the app's drill identity and the slug of its project |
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

GitHub gives repos created after 15 July 2026 an OIDC subject that holds the owner ID and the repo ID. The names can change, but the IDs cannot. Every caller repo trust rule in Slipway uses this form. The `job_workflow_ref` claim still names the Slipway repo by owner and name.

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

Do these steps once per platform. `scripts/pin-slipway.sh`, `scripts/check-pins.sh`, `scripts/new-app.sh` and `scripts/rollback-guard.sh` need bash 4 or newer. On macOS, run `brew install bash`. The infra code needs OpenTofu 1.12 or newer. The infra workflow installs its own. Keep the filled-in infra files in a private repo. Account IDs are not secrets, but they map your setup.

1. Create two Cloudflare accounts: one serves traffic, one holds backups and OpenTofu state.
2. Create a Hetzner project for production only.
3. Fork or create the Slipway repo as a public repo. Service repos check out its Kamal lockfile with their own token, and servers pull its backup image without a login.
4. Run the `backup-image` workflow on `main` of the Slipway repo. GHCR makes a new package private, and the repo's visibility does not carry over. Open the package `<slipway repo>-backup`, then set its visibility to Public.
5. Create a private infra repo. In its settings, create the environment `infra-apply`. Set its deployment branches to `main` only. In a private repo, this needs GitHub Pro, Team or Enterprise. GitHub Free has no environments there.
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
14. In the infra repo, set the variables `INFISICAL_APPLY_IDENTITY_ID`, `INFISICAL_APPLY_PROJECT`, `INFISICAL_PLAN_IDENTITY_ID` and `INFISICAL_PLAN_PROJECT`. The two `PROJECT` variables take the project slugs, not the names. Copy each slug from the project's **Settings** > **General**.
15. In the Tailscale policy file, add `"tag:slipway-infra": ["autogroup:admin"]` to `tagOwners`. The infra identity carries this tag, and it owns the server and CI tags.
16. In Tailscale, create the federated identity `infra-apply` for the issuer `https://token.actions.githubusercontent.com`. Set the infra apply subject. Under **Custom claims**, add `job_workflow_ref` with the value `OWNER/slipway/.github/workflows/infra.yml@*`. Give it the scopes `policy_file`, `auth_keys` and `federated_keys`, and the tag `tag:slipway-infra`. Put its client ID and audience in the infra repo variables `TS_INFRA_CLIENT_ID` and `TS_INFRA_AUDIENCE`.
17. Create the federated identity `infra-plan` with the infra plan subject, the same custom claim and the scope `all:read`. Put its client ID and audience in `TS_INFRA_PLAN_CLIENT_ID` and `TS_INFRA_PLAN_AUDIENCE`.
18. Copy `infra/envs/prod/`, `templates/infra-repo/.github/` and `scripts/refresh-cloudflare-ips.sh` into the infra repo. Commit `infra/envs/prod/.terraform.lock.hcl` with them. The workflow never changes that file, and it stops when the file is missing. After you change a provider version, run `tofu init -upgrade -backend=false`, then `tofu providers lock -platform=linux_amd64`, and commit the file.
19. In the copied `main.tf`, change each module `source = "../../modules/<name>"` to `source = "git::https://github.com/<owner>/slipway.git//infra/modules/<name>?ref=<full-sha>"`.
20. Copy `backend.hcl.example`, `terraform.tfvars.example` and `apps.auto.tfvars.json.example` to the same names without `.example`. Fill in every `<...>` value.
21. From a Slipway checkout, preview the pin with `scripts/pin-slipway.sh --repo <owner>/<slipway-repo> <full-sha> <infra repo>`. Read the diff. Then run the same command with `--write`.
22. For the first apply only, set `overwrite_existing_tailnet_policy = true`. Merge to `main`. The infra workflow applies. Set it back to `false`.
23. In Cloudflare, create one Origin CA certificate per app host (recommended), or one certificate for your zone. One certificate per host keeps each app's TLS key separate. A shared zone certificate exposes every app's origin TLS if one app leaks. Keep the certificate and key for each app's Infisical project. See [docs/design.md](docs/design.md#apps-on-one-zone-share-one-tls-key).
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

Do these steps for each new app, in its own repo. The workflows and trust rules assume the default branch is `main`. The repo needs its own workflow with the name `ci` that runs on each push to `main`. The templates ship none, because only you know the tests of your app. The deploy waits for it. The app must already serve `GET /up` and `GET /version.json` and accept `ARG GIT_SHA` in its Dockerfile. The image must have a command that applies every pending migration and exits. The pre-deploy hook runs it as the owner role.

On the server, the app must not migrate at start. Its role `<db>_app` has no DDL rights. A start that runs DDL stops with `permission denied for schema public`, and the deploy fails after about two minutes. Only a deploy runs the pre-deploy hook. `kamal app boot` does not, so a restore ends with a deploy too.

The CI smoke test runs no hook. It starts the image as a superuser on an empty database, with only `DATABASE_URL` and `PORT` set. If your `/up` needs the schema, the start command may apply pending migrations there. When nothing is pending, it must run no DDL, not even `CREATE TABLE IF NOT EXISTS`.

`scripts/new-app.sh` does steps 1 to 4, 14 and 15, and prints the entry for step 5. Run it from a Slipway checkout at the commit that you pin. It needs bash 4 or newer, `gh`, `jq` and `patch`. `--help` lists the flags. It is a dry run until you pass `--write`. It checks the repo's OIDC subject prefix with `gh`, stops if the repo still uses the old subject without IDs, and warns if `gh` cannot read the prefix or if the default branch is not `main`. It ends with the steps that are left.

1. Copy `templates/service/.github/`, `templates/service/config/deploy.yml`, `templates/service/.kamal/secrets` and `templates/service/.kamal/hooks/pre-deploy` into the service repo. Keep the hook executable.
2. Replace every `<...>` value in those files. Use a `service` name that no other app on the server uses. Write it as plain text, and give the `app` input of each workflow the same name. Set `MIGRATIONS_TABLE` and `MIGRATIONS_COLUMN` for your migration tool. The template lists common tools. Set `migrate_command` in the hook.
3. Keep the `permissions` block of each job in the copied workflows. A called workflow gets no more permissions than its caller grants. If the repo is private and not on GitHub Enterprise Cloud, set `attest: false`, because GitHub does not support attestations there.
4. Read the IDs of the service repo as in [Find the OIDC subject of a repo](#find-the-oidc-subject-of-a-repo).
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
10. Create the machine identity `<app>-deploy` with OIDC auth, as in platform step 12. Set the subject to `repo:OWNER@OWNER_ID/REPO@REPO_ID:ref:refs/heads/main` and the claim `job_workflow_ref` to `OWNER/slipway/.github/workflows/deploy.yml@*, OWNER/slipway/.github/workflows/rollback.yml@*`. The comma separates two allowed values. Only these two workflows use this identity. Add it to the project `<app>` with the role Viewer, and to no other project.
11. Create the identity `<app>-drill` with the same subject and the claim `job_workflow_ref` set to `OWNER/slipway/.github/workflows/restore-drill.yml@*`. Add it to the project `<app>-drill` with the role Viewer, and to no other project.
12. In Healthchecks.io, create two checks: a daily backup check and a monthly drill check. Put their ping URLs in step 8. Check that each one has an integration that alerts you. A check made through the API has none unless you set `channels`. The free plan holds 20 checks, which is enough for 8 apps next to a self-hosted Infisical and the drift check. See [What it costs](docs/design.md#what-it-costs).
13. In the service repo, set the GitHub variables `TS_CLIENT_ID` and `TS_AUDIENCE` (from step 5), `INFISICAL_IDENTITY_ID`, `INFISICAL_PROJECT`, `INFISICAL_DRILL_IDENTITY_ID` and `INFISICAL_DRILL_PROJECT`. The two `PROJECT` variables take the slugs of steps 8 and 9. With a self-hosted Infisical, also set a seventh, `INFISICAL_API_URL`, to `https://<server>.<tailnet>.ts.net`. Without it, the workflows ask Infisical Cloud. Add no Actions secrets.
14. From a Slipway checkout, run `scripts/pin-slipway.sh --repo <owner>/<slipway-repo> <full-sha> <service repo>`. Read the diff. A SHA must be a commit on the default branch of the Slipway repo. `--allow-unmerged` skips that check. Use it only for a commit that you reviewed.
15. Run it again with `--write`.
16. From a Slipway checkout, on a machine on the tailnet, make the app's database and roles on the server's shared Postgres. The script reads the three URLs and sends the SQL on stdin. It sets a `statement_timeout` of 60 seconds and an `idle_in_transaction_session_timeout` of 5 minutes on `<db>_app` only. Change them with `--statement-timeout` and `--idle-in-transaction-timeout`. A second run reasserts all role attributes, grants and default privileges, and updates the passwords, the two timeouts and the connection limit. Pass the same flags on every run, because each run sets both timeouts and the connection limit.

    ```sh
    DOCKER_HOST=ssh://deploy@<server> infisical run --env=prod --projectId=<id of project <app>> -- scripts/app-database.sh <app>
    ```

17. From the service repo, boot the backup accessory once with the pinned Kamal version in `kamal/Gemfile.lock`. Kamal logs in to GHCR on the server before each boot, so it needs a token with `read:packages`. Log out after the boot, so that no long-lived token stays on the server. If the app comes back after a retirement, do not boot. Follow [docs/retire-an-app.md](docs/retire-an-app.md#bring-an-app-back-under-the-same-name).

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
- Upgrade Slipway: read [CHANGELOG.md](CHANGELOG.md), then run `scripts/pin-slipway.sh --repo <owner>/<slipway-repo> <full-sha> <repo>` to preview the diff. Run it again with `--write` to apply. It does not update the files that you copied. It moves every pin and checks that the backup image exists. When `gh` is installed, it verifies the backup image provenance and stops if `gh` is not signed in or verification fails.
- After a Kamal upgrade: run `kamal proxy reboot` once per server.

<details>
<summary>Diagram: what a named infra run can and cannot do</summary>

```mermaid
flowchart TD
  PR["Pull request in the infra repo"] --> PG{"What does the plan guard see?"}
  PG -- "nothing that it refuses" --> OK["Merge. The normal apply runs"]
  PG -- "a step that one input allows" --> WARN["Warning. After the merge, the normal apply fails on purpose"]
  PG -- "anything else" --> NO["Refused. The run fails"]
  WARN --> RUN["Manual run on the default branch, with one input"]
  RUN --> UNL["unlock_server: turn the delete and rebuild protection off"]
  RUN --> RES["resize_server: change the type, or turn the Hetzner backups off"]
  RUN --> REP["replace_server: new server, new disk, new tailnet key"]
  RUN --> DES["destroy_server: delete the server and its disk"]
  REP -- "the old server exists" --> LOCK{"Is its protection off?"}
  DES --> LOCK
  LOCK -- "no" --> FIRST["Refused. Run unlock_server first"]
  LOCK -- "yes" --> ONE
  REP -- "the old server is gone" --> ONE
  UNL --> ONE{"Exactly one such change for that name, and nothing else that the guard refuses?"}
  RES --> ONE
  ONE -- "no" --> NO
  ONE -- "yes, with mode apply" --> APPLY["Apply this plan, with every other merged change in it"]
```

Built and tested with local stand-ins. Not yet run on real accounts.

Limits: `replace_server` needs no pull request first. No input lets a run delete a backup bucket, weaken its lock, delete a volume, rename a server or change its `public_net`, `iso` or `rescue`. A tainted server that is locked needs a [state change by hand](docs/host-replacement.md#a-tainted-server). The guard sees one plan only. It cannot see a change by hand, a laptop apply or the rules of a lock that an earlier plan forgot.

</details>

<details>
<summary>Diagram: backup, monthly drill and manual restore</summary>

```mermaid
flowchart TD
  DB[("platform-db")] -- "nightly, one snapshot" --> BK["Backup container of the app: dump, encrypt, write a receipt"]
  BK --> R2[("R2 bucket of the app, locked for 35 days")]
  DR["Monthly drill: claim the server, start a scratch Postgres"] --> AGE{"Is the newest dump at most 26 hours old, with a name that fits?"}
  R2 --> AGE
  AGE -- "yes" --> CMP{"Restore into the scratch Postgres. Does the receipt match?"}
  AGE -- "no" --> BAD["The drill fails and sends no ping"]
  CMP -- "no" --> BAD
  CMP -- "yes" --> PING["Ping Healthchecks.io"]
  PING --> CLEAN["Remove the scratch Postgres and the claim"]
  BAD --> CLEAN
  R2 --> NEW["Restore by hand, steps 1 to 7: restore a dump into a new database"]
  NEW --> MATCH{"Step 8: does the receipt match?"}
  MATCH -- "no" --> OTHER["Stop. Pick another dump. The live database is unchanged"]
  MATCH -- "yes" --> S9["Step 9: ask the owner, turn Actions off, read the live SHA from the server"]
  S9 --> S10["Step 10: ask the owner, show the 503 page, stop the app"]
  S10 --> S11["Step 11: rename the databases, so the restored one is live"]
  S11 --> S12["Step 12: set the roles and grants with app-database.sh"]
  S12 --> S13["Step 13: turn Actions on, deploy that SHA with first_deploy, end the 503 page"]
  S13 --> S14["Steps 14 to 16: check the release, take a backup, drop the old database after 7 days"]
```

Built and tested with local stand-ins. Not yet run on real accounts.

Limits: the drill never touches `platform-db`, and it proves the newest dump only. It pings before the cleanup, so a green check and a red job can both be true. Then a copy of production can still be on the server. The backup is proven only if the last ping and the line `Drill passed` in the log are from this run, because a check stays green after an older ping. See [docs/design.md](docs/design.md#a-green-check-and-a-red-job-can-both-be-true). A restore loses every write after the dump, and visitors get a 503 from step 10 to step 13. Step 16 needs the OK of the owner too. This is the path for one damaged or missing database. A lost server has [its own path](docs/restore.md#if-the-whole-server-is-gone).

</details>

## What is not verified yet

[tests/e2e](tests/e2e/README.md) runs the kit on one machine with local stand-ins for the accounts. These items need a live run on a throwaway server.

- `kamal deploy --skip-push --version=<sha>` with both flags together.
- The server pulling from GHCR with the job's `GITHUB_TOKEN`.
- Kamal over Tailscale SSH. Kamal 2.13.0 logged in with the `none` method to a local OpenSSH server, which is the method that Tailscale SSH uses. A real tailnet was not tested.
- The immutable OIDC subjects for `pull_request` and `environment` jobs. GitHub documents only the branch form. Slipway assumes the same prefix.
- The Infisical and Tailscale claim rules on `job_workflow_ref`. That includes the list of two workflows on `<app>-deploy` and the custom claim on the two Tailscale infra identities. We read the list rule in the Infisical source and ran its matcher on sample values.
- An Infisical project whose slug differs from the app name.
- The tailnet policy `tests` and `sshTests` blocks at plan time. The module tests check the policy with a mock provider only.
- The infra plan with read-only tokens and `-lock=false` on the R2 state bucket.
- Multi-line PEM values through `.kamal/secrets`.
- The backup container name `<app>-backup` that the drill and the rollback use.
- The OpenTofu S3 lockfile on R2.
- Outbound Healthchecks.io pings from the server and CI, and inbound UptimeRobot checks through Cloudflare and the firewall.
- `actions/attest` and `gh attestation verify` on a real deploy, including the `job.workflow_*` values in `toJSON(job)` inside a reusable workflow.
- The registry lookup of the deploy workflow on GHCR, most of all its answer for a package that does not exist yet. `tests/deploy-image.sh` uses a local registry.
- The reuse of a verified image in a second run of the same commit.
- The deploy path on amd64. The local pass ran on arm64.
- Syft reading a private GHCR image with the credentials from `docker login`.
- The WAF and rate-limit rulesets on a real Free zone, where Cloudflare may already have a managed WAF ruleset.
- One Origin CA certificate per app host.
- An alert from Healthchecks.io that reaches a person.
- Zone-level Authenticated Origin Pulls. No Slipway origin verifies the certificate yet.
- `kamal accessory boot all -d <server>` for the platform service, which has accessories and no app role. `tests/e2e` booted it with Kamal 2.13.0 on a local machine. A live server is still untested.
- The pre-deploy hook on a live server. `tests/e2e` ran it in a deploy with Kamal 2.13.0 on a local machine. The hook has since moved to `kamal config`, and that part ran with a stand-in for Docker only.
- `samenet` in `pg_hba.conf` on the `kamal` network of a real server. The tests use a user-defined Docker network.
- The migration container with `--memory` and `--tmpfs /tmp` on a real deploy. The cap is 512 MB by default.
- The memory of a deploy next to the running apps, and next to a drill. [docs/design.md](docs/design.md#how-many-apps-fit-on-one-server) adds up the caps only.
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
