# Reference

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
| `docs/` | Guides and runbooks for setup, operations, security, restore, server replacement, retiring an app, secret rotation and self-hosted Infisical |

## Values that you set

Slipway hardcodes no account in its workflows, templates or infra code. You set these values.

| Value | Where you set it |
|---|---|
| GHCR owner | Taken from the repo owner at run time. Images are `ghcr.io/<owner>/<app>` and `ghcr.io/<owner>/<slipway repo>-backup`. |
| App name | Input `app` (string, required) of the deploy, rollback and drill workflows. Give all three the same name. It must equal `service` in `config/deploy.yml`, and `image` there must be `<owner>/<app>` in lowercase. The deploy stops otherwise. The rollback and the drill do not check it. |
| App folder, public URL | Inputs `app_dir` (string, default `.`) and `app_url` (string, required) of the deploy and rollback workflows |
| App container port | Input `app_port` (number, default `3000`) of the deploy workflow: port the app listens on inside the container |
| Server of the drill | Input `host` (string, required) of the drill workflow |
| Infisical environment | Input `environment` (string, default `prod`) of the deploy, rollback, drill and infra workflows |
| Infisical URL | Input `infisical_url` (string, default `""`), then the GitHub variable `INFISICAL_API_URL`, then `https://app.infisical.com`. Set the variable in each repo for a self-hosted Infisical. |
| Infisical secret folder | Input `secret_path` (string, default `/`) of the deploy, rollback, drill and infra workflows |
| CI Tailscale tag | Input `tailscale_tags` (string, default `""`) of the deploy, rollback and drill workflows. Empty means `tag:ci-<app>`. |
| Ruby version for Kamal | Input `ruby_version` (string, default `"3.4"`) of the deploy and rollback workflows |
| Provenance and SBOM | Input `attest` (boolean, default `true`) of the deploy workflow. A private repo on GitHub Free, Pro or Team sets `false`. Then every run builds the image again. |
| Commit to deploy | Input `sha` (string, default `""`) of the deploy workflow: a full 40-character SHA on the default branch. Empty means the commit that CI tested, or the commit of the run. |
| First deploy | Input `first_deploy` (boolean, default `false`) of the deploy workflow. Set it only in a manual run, for the first deploy of an app, its first deploy onto a replaced server, or the deploy at the end of a restore. |
| Rollback target, confirmation, migrations folder, rollback host | Inputs `sha` (string, required), `confirm` (string, required, must equal `app`), `migrations_dir` (string, required) and `host` (string, default `""`) of the rollback workflow |
| Rollback contract marker | Input `contract_marker` (string, default `"-- contract:"`) of the rollback workflow: extra case-insensitive text that marks a contract migration |
| SSH user | Input `ssh_user` (string, default `deploy`) of the rollback and drill workflows |
| Override unknown migration placement | Input `confirm_unapplied_migrations` (boolean, default `false`) of the rollback workflow. Set `true` only after checking that none of the unplaced migrations ran in production. |
| Maximum dump age for drill | Input `max_dump_age_hours` (number, default `26`) of the drill workflow. The drill fails when the newest dump is older than this. |
| Scratch Postgres image for drill | Input `scratch_image` (string, default is the pinned Postgres 18 image digest matching `images/backup/Dockerfile`) of the drill workflow |
| Limits of the drill's scratch Postgres | Inputs `scratch_memory` (string, default `512m`) and `scratch_cpus` (string, default `"1"`) of the drill workflow |
| Infra workflow mode and folder | Inputs `mode` (string, required: `plan`, `apply` or `drift`) and `working_directory` (string, default `infra/envs/prod`) of the infra workflow |
| Infra apply environment and OpenTofu version | Inputs `apply_environment` (string, default `infra-apply`) and `tofu_version` (string, default `"1.13.11"`) of the infra workflow |
| Infra runner tailnet tags | Inputs `plan_tailnet_tag` (string, default `tag:ci-infra-plan`) and `apply_tailnet_tag` (string, default `tag:ci-infra`) of the infra workflow, for a self-hosted Infisical |
| `TS_CLIENT_ID`, `TS_AUDIENCE` | GitHub variables in each service repo. The infra outputs `ts_client_ids` and `ts_audiences` give them per app. |
| `INFISICAL_IDENTITY_ID`, `INFISICAL_PROJECT` | GitHub variables in each service repo: the ID of the app's deploy identity and the slug of its project. The slug does not have to equal the app name. |
| `INFISICAL_DRILL_IDENTITY_ID`, `INFISICAL_DRILL_PROJECT` | GitHub variables in each service repo: the ID of the app's drill identity and the slug of its project |
| `INFISICAL_PLAN_IDENTITY_ID`, `INFISICAL_PLAN_PROJECT`, `INFISICAL_APPLY_IDENTITY_ID`, `INFISICAL_APPLY_PROJECT` | GitHub variables in the infra repo |
| `TS_INFRA_PLAN_CLIENT_ID`, `TS_INFRA_PLAN_AUDIENCE`, `TS_INFRA_CLIENT_ID`, `TS_INFRA_AUDIENCE` | GitHub variables in the infra repo |
| Resource name prefix | `name_prefix` (string, default `"slipway"`) in `terraform.tfvars` |
| Servers, types, locations | `servers` (required map of server name to object) in `terraform.tfvars`. Each object takes `server_type` (string), `location` (string) and `delete_protection` (bool, default `true`). |
| Delete and rebuild protection of a server | `delete_protection` (bool, default `true`) in each `servers` entry. Set `false` only to replace or remove it. |
| Server to unlock, resize, replace or delete | Inputs `unlock_server`, `resize_server`, `replace_server` and `destroy_server` (string, default `""`) of a manual infra run on the default branch. Set at most one. Unlock a server before you replace or delete it. See [host-replacement.md](host-replacement.md). |
| Operator SSH public key | `operator_public_key` (string, required) in `terraform.tfvars`: one-line OpenSSH public key for OpenSSH login as `deploy` when Tailscale SSH is off |
| Direct Tailscale UDP port | `allow_tailscale_direct` (bool, default `true`) in `terraform.tfvars`: opens UDP 41641 for direct Tailscale paths |
| `HC_DRIFT_URL` | Optional. A Healthchecks.io ping URL in the Infisical project `slipway-infra-plan`. The nightly drift job pings it. |
| Self-hosted Infisical server | `infisical_server` (string, default `""`) in `terraform.tfvars`. Empty means Infisical Cloud. |
| Shared Postgres and collector of each server | `platform/config/deploy.yml` and `platform/config/deploy.<server>.yml` in the infra repo, from `templates/platform/` |
| Apps, host names, servers, repo IDs | `apps` (list of objects, default `[]`) in `apps.auto.tfvars.json`. Each object takes `name`, `hostname`, `server`, `repo` (strings) and `ci_enabled` (bool, default `true`). |
| CI access of an app | `ci_enabled` (bool, default `true`) of an app in `apps.auto.tfvars.json`. `false` removes its Tailscale identity and keeps its DNS record and bucket. |
| Slipway repo | `slipway_repo` (string, required) in `terraform.tfvars` |
| Initial tailnet policy takeover | `overwrite_existing_tailnet_policy` (bool, default `false`) in `terraform.tfvars`. Set `true` once on the first apply only. |
| Cloudflare IP ranges | `cloudflare_ips` (required object with `ipv4` and `ipv6` string lists) in `cloudflare-ips.auto.tfvars.json`, refreshed by `scripts/refresh-cloudflare-ips.sh` |
| Zone ID, backup account ID, bucket prefix | `cloudflare_zone_id`, `cloudflare_backup_account_id` and `backup_bucket_prefix` (strings, required) in `terraform.tfvars` |
| WAF ruleset, rate limit | `waf_managed_ruleset` (string, default `"free"`) and `rate_limit` (object, default `{}`, `null` removes the rule) in `terraform.tfvars`. Nested `rate_limit` defaults: `paths` `["/"]`, `requests_per_period` `300`, `period` `10`, `mitigation_timeout` `10`. The defaults fit the Cloudflare Free plan. |
| Authenticated Origin Pulls certificate | `TF_VAR_origin_pull_certificate` (`origin_pull_certificate`, sensitive object with `certificate` and `private_key` strings, default `null`). Leave it unset until the origin verifies it. See [design.md](design.md). |
| GitHub branch rulesets | `github_owner` (string, default `null`) and `github_repositories` (map of repo name to object, default `{}`) in `terraform.tfvars`. Each object takes `required_checks` (list of strings) and `required_approvals` (number, default `0`). Empty `github_repositories` skips the GitHub provider work. |
| Tailscale tags | `tailscale_tags` (object) in `terraform.tfvars`. Defaults: `infra` `"tag:slipway-infra"`, `server` `"tag:server"`, `ci_prefix` `"tag:ci-"`, `agent` `"tag:agent"`, `dev` `"tag:dev"`, `infra_ci` `"tag:ci-infra"`, `infra_plan_ci` `"tag:ci-infra-plan"`. Each tag starts with `tag:`, and no two are the same. |
| State encryption passphrase | `TF_VAR_state_passphrase` (`state_passphrase`, sensitive string, required, at least 16 characters) from Infisical |
| State bucket and endpoint | `backend.hcl` |
| Kamal service, host, bucket, age public key, migrations table | `config/deploy.yml` from `templates/service/` |
| Migrate command | `migrate_command` in `.kamal/hooks/pre-deploy` from `templates/service/` |
