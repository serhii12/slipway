# What works today

These tables show what the kit can do, what it cannot do and how far each part is tested. [What is not verified yet](#what-is-not-verified-yet) lists each item that needs a live run. For pictures, see [the deploy](deploy-flow.md), [the server](access.md) and [infra runs, backups and restores](operations.md).

## Works and tested

The workflows of this repo run these tests on every pull request, except the last row. They use local containers, mock providers and small samples, not real accounts.

| What works | Test |
|---|---|
| Dump one app's database, encrypt it with age and store a receipt of the same snapshot, within the 128 MiB limit | [tests/backup-restore.sh](../tests/backup-restore.sh) |
| Fail a drill when the receipt differs, the dump is old, its name does not fit or its migrations table is empty | [tests/backup-restore.sh](../tests/backup-restore.sh) |
| Run one drill at a time on a server, and fail a drill that cannot clean up | [tests/restore-drill.sh](../tests/restore-drill.sh) |
| Keep each Postgres role in its own app's database, over TLS only, with no superuser login over the network | [tests/backup-restore.sh](../tests/backup-restore.sh) |
| Make an app's database and roles, rotate their passwords and refuse a wrong URL | [tests/backup-restore.sh](../tests/backup-restore.sh), [tests/app-database.sh](../tests/app-database.sh) |
| Build or reuse an image, refuse one with a wrong label or digest, and refuse an accessory with a port outside loopback, host networking or a hidden Docker flag in the fields that the check reads. `gh` and Kamal are stand-ins. | [tests/deploy-image.sh](../tests/deploy-image.sh) |
| Fail the Cloudflare IP check when the list is stale, empty or a download fails. `curl` is a stand-in. | [tests/cloudflare-ips.sh](../tests/cloudflare-ips.sh) |
| Remove typed text from synthetic auth log lines, and keep normal login lines, in the pinned collector | [tests/collector-auth-log.sh](../tests/collector-auth-log.sh) |
| Refuse a rollback across common forms of a migration that can break the old code | [tests/rollback-guard.sh](../tests/rollback-guard.sh) |
| Refuse a plan that deletes a backup or weakens its lock, or that unlocks, resizes, replaces or deletes a server without the named run | [tests/plan-guard.sh](../tests/plan-guard.sh) |
| Forget the bucket of a retired app, and delete neither the bucket nor its lock | [infra/modules/r2-backups/tests/retire.sh](../infra/modules/r2-backups/tests/retire.sh) |
| Refuse a trust rule with a wildcard or without an ID, one repo for two apps, and an app on the Infisical server | [infra/modules/tailnet/tests/policy.tftest.hcl](../infra/modules/tailnet/tests/policy.tftest.hcl) |
| Render Hetzner firewall rules (TCP 80 and 443 from Cloudflare, optional UDP 41641, no port 22) and the `00-slipway.conf` sshd drop-in lines, with mock providers | [infra/modules/hetzner-server/tests/server.tftest.hcl](../infra/modules/hetzner-server/tests/server.tftest.hcl) |
| Render proxied Cloudflare DNS records, Full (strict) TLS, managed WAF rulesets, edge rate limit and optional Authenticated Origin Pulls, with a mock provider | [infra/modules/cloudflare-dns/tests/edge.tftest.hcl](../infra/modules/cloudflare-dns/tests/edge.tftest.hcl) |
| Pin a service repo or infra repo to one Slipway commit on the default branch | [tests/pin-slipway.sh](../tests/pin-slipway.sh) |
| Fill in the files of a new app, and refuse a bad name, a repo without IDs and a symlink. `gh` is a stand-in. | [tests/new-app.sh](../tests/new-app.sh) |
| Deploy, roll back, back up, drill and restore on one local machine, with two apps. A person runs this. CI does not. | [tests/e2e/README.md](../tests/e2e/README.md) |

## Built, never run on real accounts

| What is built | File |
|---|---|
| Make a Hetzner server with its firewall, Docker and Tailscale | [infra/modules/hetzner-server/main.tf](../infra/modules/hetzner-server/main.tf) |
| Deploy with Kamal over Tailscale SSH, with no SSH key in CI | [.github/workflows/deploy.yml](../.github/workflows/deploy.yml) |
| Trust GitHub OIDC by immutable repo IDs in Tailscale | [infra/modules/tailnet/main.tf](../infra/modules/tailnet/main.tf) |
| Fetch the app secrets from Infisical with OIDC, and drop them after Kamal | [.github/workflows/deploy.yml](../.github/workflows/deploy.yml) |
| Sign the provenance and the SBOM of an app image, and verify both before the deploy | [.github/workflows/deploy.yml](../.github/workflows/deploy.yml) |
| Lock each dump in R2 for 35 days and delete it after 42 | [infra/modules/r2-backups/main.tf](../infra/modules/r2-backups/main.tf) |
| Set Cloudflare DNS, Full (strict) TLS, managed WAF rules and one rate limit | [infra/modules/cloudflare-dns/main.tf](../infra/modules/cloudflare-dns/main.tf) |
| Plan a pull request with read-only tokens, apply after the merge and check for drift every night | [.github/workflows/infra.yml](../.github/workflows/infra.yml) |
| Unlock, resize, replace or delete a server in a named run | [host-replacement.md](host-replacement.md) |
| Run Infisical on a server of its own, and restore it | [self-hosted-infisical.md](self-hosted-infisical.md) |
| Cut off an app's CI, or retire the app | [retire-an-app.md](retire-an-app.md) |
| Send traces, metrics and logs to a real telemetry backend | [templates/platform/otel/collector.yaml](../templates/platform/otel/collector.yaml) |

## Not possible by design

| What you cannot do | File |
|---|---|
| Protect an app from the CI of another app on the same server. The `deploy` user is root there through Docker. | [infra/modules/hetzner-server/cloud-init.yaml](../infra/modules/hetzner-server/cloud-init.yaml) |
| Prove at the server that a request came through your own Cloudflare zone | [design.md](design.md#the-origin-cannot-check-the-pull-certificate) |
| Restore to any point in time, or restore a live database without downtime. Writes after the dump are lost. | [restore.md](restore.md) |
| Roll back the database, or roll back to an image that is no longer on the server | [.github/workflows/rollback.yml](../.github/workflows/rollback.yml) |
| Sign images of a private repo on GitHub Free, Pro or Team | [design.md](design.md#every-image-has-a-signed-provenance-and-an-sbom) |
| Put two apps in one repo | [infra/modules/tailnet/variables.tf](../infra/modules/tailnet/variables.tf) |
| Delete a backup bucket, its lock or its lifecycle rule through OpenTofu | [infra/modules/r2-backups/main.tf](../infra/modules/r2-backups/main.tf) |
| Run the drill workflow for a self-hosted Infisical. A person runs that drill. | [self-hosted-infisical.md](self-hosted-infisical.md#drill-the-infisical-backup) |
| Serve apps from two Cloudflare zones in one environment, unless you change its `main.tf` | [infra/envs/prod/main.tf](../infra/envs/prod/main.tf) |
| Update the files that you copied from `templates/` with the pin script. It moves pins only. | [scripts/pin-slipway.sh](../scripts/pin-slipway.sh) |
| See a change by hand, or more than one plan, in the plan guard | [scripts/plan-guard.sh](../scripts/plan-guard.sh) |

## Out of scope

| What you bring or do yourself | File |
|---|---|
| The `ci` workflow and the tests of your app | [templates/service/.github/workflows/deploy.yml](../templates/service/.github/workflows/deploy.yml) |
| The migrate command of your app | [templates/service/.kamal/hooks/pre-deploy](../templates/service/.kamal/hooks/pre-deploy) |
| New tokens, passwords and age keys, and their rotation | [secret-rotation.md](secret-rotation.md) |
| The telemetry backend | [templates/platform/config/deploy.yml](../templates/platform/config/deploy.yml) |
| A move of an app to another server | [host-replacement.md](host-replacement.md#remove-a-server) |
| The removal of a retired app's database, roles and containers | [retire-an-app.md](retire-an-app.md#retire-an-app-for-good) |
| Upgrades of Docker on a server | [infra/modules/hetzner-server/cloud-init.yaml](../infra/modules/hetzner-server/cloud-init.yaml) |
| Upgrades to a new Postgres major | [.github/dependabot.yml](../.github/dependabot.yml) |
| Upgrades of a self-hosted Infisical | [self-hosted-infisical.md](self-hosted-infisical.md#upgrades) |
| The approval of a deploy, rollback, restore, reboot, payment, data delete or live account change that an agent proposes | [AGENTS.md](../AGENTS.md#stop-and-ask) |

## What is not verified yet

[tests/e2e](../tests/e2e/README.md) runs the kit on one machine with local stand-ins for the accounts. These items need a live run on a throwaway server.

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
- The memory of a deploy next to the running apps, and next to a drill. [design.md](design.md#how-many-apps-fit-on-one-server) adds up the caps only.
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
- Steps 9 and 13 of [restore.md](restore.md) on GitHub: Actions off and on again, and the list of runs while Actions is off.
- Every step in [retire-an-app.md](retire-an-app.md).
- `tofu init -lockfile=readonly` with all four providers on a GitHub runner. It passed on macOS.
- The blanked job env in the infra workflow, and the drift ping.
- The tailnet policy test that denies servers the self-hosted Infisical.
- cloud-init on a real server with the `json-file` log driver and `tailscale set --auto-update`.
- The new operator key in `authorized_keys` of an existing server.
