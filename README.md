# Slipway

Slipway is a shared deploy kit for small web apps on one Hetzner server behind Cloudflare. Every service repo calls its reusable workflows. A commit becomes a verified, backed-up service with no deploy panel and no long-lived secret in GitHub.

Each deploy does these steps:

1. Build the image once, tagged with the full commit SHA.
2. Run that exact image against an empty Postgres. It must migrate, answer 200 on `/up` and report the SHA on `/version.json`.
3. Push the tested image to GHCR.
4. Write an SBOM of the pushed digest. Sign build provenance and the SBOM as GitHub artifact attestations.
5. Verify the provenance of that digest. A failed check stops the deploy.
6. Install Kamal from a lockfile with checksums.
7. Join the tailnet and read the app secrets, both with GitHub OIDC.
8. Run `kamal deploy` with that SHA. kamal-proxy moves traffic only after `/up` answers 200.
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
| `templates/infra-repo/` | Workflow for your private infra repo |
| `scripts/pin-slipway.sh` | Pins a service repo or infra repo to one Slipway commit |
| `scripts/rollback-guard.sh` | Refuses a rollback across a migration that can break the old code |
| `scripts/check-pins.sh` | Fails when two copies of a pinned image, tool or action differ |
| `scripts/refresh-cloudflare-ips.sh` | Refreshes the Cloudflare IP list for the firewall |
| `skills/` | Read-only agent skills: preflight, diagnose, release-check, restore-drill, maintenance |
| `docs/` | Design, restore, host replacement and secret rotation |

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

The `deploy` user is in the `docker` group, which is root on that server. Thus apps that must not reach each other need separate servers. See [docs/design.md](docs/design.md).

## Values that you set

Slipway hardcodes no account. You set these values.

| Value | Where you set it |
|---|---|
| GHCR owner | Taken from the repo owner at run time. Images are `ghcr.io/<owner>/<app>` and `ghcr.io/<owner>/<slipway repo>-backup`. |
| App name, app folder, public URL | Inputs `app`, `app_dir`, `app_url` of the deploy, rollback and drill workflows |
| Infisical environment | Input `environment`, default `prod` |
| Provenance and SBOM | Input `attest`, default `true`. A private repo on GitHub Free, Pro or Team sets `false`. |
| First deploy | Input `first_deploy`, default `false`. Set `true` for the first deploy of an app only. |
| Migrations folder, rollback host | Inputs `migrations_dir` and `host` of the rollback workflow |
| `TS_CLIENT_ID`, `TS_AUDIENCE` | GitHub variables in each service repo. The infra outputs `ts_client_ids` and `ts_audiences` give them per app. |
| `INFISICAL_IDENTITY_ID`, `INFISICAL_PROJECT` | GitHub variables in each service repo: the app's deploy identity and project |
| `INFISICAL_DRILL_IDENTITY_ID`, `INFISICAL_DRILL_PROJECT` | GitHub variables in each service repo: the app's drill identity and project |
| `INFISICAL_PLAN_IDENTITY_ID`, `INFISICAL_PLAN_PROJECT`, `INFISICAL_APPLY_IDENTITY_ID`, `INFISICAL_APPLY_PROJECT` | GitHub variables in the infra repo |
| `TS_INFRA_PLAN_CLIENT_ID`, `TS_INFRA_PLAN_AUDIENCE`, `TS_INFRA_CLIENT_ID`, `TS_INFRA_AUDIENCE` | GitHub variables in the infra repo |
| Servers, types, locations | `servers` in `terraform.tfvars` |
| Apps, host names, servers, repo IDs | `apps` in `apps.auto.tfvars.json` |
| Slipway repo | `slipway_repo` in `terraform.tfvars` |
| Zone ID, backup account ID, bucket prefix | `terraform.tfvars` |
| WAF ruleset, rate limit | `waf_managed_ruleset` and `rate_limit` in `terraform.tfvars`. The defaults fit the Cloudflare Free plan. |
| Authenticated Origin Pulls certificate | `TF_VAR_origin_pull_certificate`. Leave it unset until the origin verifies it. See [docs/design.md](docs/design.md). |
| Tailscale tags | `tailscale_tags` in `terraform.tfvars` |
| State bucket and endpoint | `backend.hcl` |
| Kamal service, host, bucket, age public key, migrations table | `config/deploy.yml` from `templates/service/` |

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

Do these steps once per platform. Keep the filled-in infra files in a private repo. Account IDs are not secrets, but they map your setup.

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
11. Create the project `slipway-infra-plan` with the environment `prod`. At `/`, add the read-only tokens with the same names, the same `TF_VAR_state_passphrase`, and `GITHUB_READ_TOKEN`.
12. Create the Infisical machine identity `infra-apply` with OIDC auth. Set the discovery URL and the issuer to `https://token.actions.githubusercontent.com`. Set the subject to the infra apply subject and the audience to `https://github.com/OWNER`. Add the claim `job_workflow_ref` with the value `OWNER/slipway/.github/workflows/infra.yml@*`. Add it to the project `slipway-infra-apply` with the role Viewer, and to no other project.
13. Create the identity `infra-plan` in the same way, with the infra plan subject. Add it to the project `slipway-infra-plan` with the role Viewer, and to no other project.
14. In the infra repo, set the variables `INFISICAL_APPLY_IDENTITY_ID`, `INFISICAL_APPLY_PROJECT`, `INFISICAL_PLAN_IDENTITY_ID` and `INFISICAL_PLAN_PROJECT`.
15. In the Tailscale policy file, add `"tag:slipway-infra": ["autogroup:admin"]` to `tagOwners`. The infra identity carries this tag, and it owns the server and CI tags.
16. In Tailscale, create the federated identity `infra-apply` for the issuer `https://token.actions.githubusercontent.com`. Set the infra apply subject. Give it the scopes `policy_file`, `auth_keys` and `federated_keys`, and the tag `tag:slipway-infra`. Put its client ID and audience in the infra repo variables `TS_INFRA_CLIENT_ID` and `TS_INFRA_AUDIENCE`.
17. Create the federated identity `infra-plan` with the infra plan subject and the scope `all:read`. Put its client ID and audience in `TS_INFRA_PLAN_CLIENT_ID` and `TS_INFRA_PLAN_AUDIENCE`.
18. Copy `infra/envs/prod/`, `templates/infra-repo/.github/` and `scripts/refresh-cloudflare-ips.sh` into the infra repo.
19. In the copied `main.tf`, change each module `source = "../../modules/<name>"` to `source = "git::https://github.com/<owner>/slipway.git//infra/modules/<name>?ref=<full-sha>"`.
20. Copy `backend.hcl.example`, `terraform.tfvars.example` and `apps.auto.tfvars.json.example` to the same names without `.example`. Fill in every `<...>` value.
21. In the infra repo, run `scripts/pin-slipway.sh --write <tag or SHA>` from a Slipway checkout. Pass the infra repo folder as the last argument.
22. For the first apply only, set `overwrite_existing_tailnet_policy = true`. Merge to `main`. The infra workflow applies. Set it back to `false`.
23. In Cloudflare, create an Origin CA certificate for your zone. Keep the certificate and key for each app's Infisical project.

Infisical Free allows 5 machine identities. Slipway needs 2 for the infra repo and 2 for each app. A second app needs a paid Infisical plan.

## Adopt Slipway in a new service

Do these steps for each new app. The app must already serve `GET /up` and `GET /version.json` and accept `ARG GIT_SHA` in its Dockerfile.

1. Copy `templates/service/.github/`, `templates/service/config/deploy.yml` and `templates/service/.kamal/secrets` into the service repo.
2. Replace every `<...>` value in those files. Use a `service` name that no other app on the server uses. Set `MIGRATIONS_TABLE` and `MIGRATIONS_COLUMN` for your migration tool. The template lists common tools.
3. Keep the `permissions` block of each job in the copied workflows. A called workflow gets no more permissions than its caller grants. If the repo is private and not on GitHub Enterprise Cloud, set `attest: false`, because GitHub does not support attestations there.
4. Read the IDs of the service repo as in [Find the OIDC subject of a repo](#find-the-oidc-subject-of-a-repo).
5. Add the app to `apps.auto.tfvars.json` in the infra repo, with its `repo` value. Merge. The infra workflow creates the DNS record, the bucket `<prefix>-<app>` with its lock, the tag `tag:ci-<app>` and the app's Tailscale identity. The apply log ends with the outputs `ts_client_ids`, `ts_audiences` and `backup_buckets`.
6. In the backup account, create an R2 API token with Object Read & Write for the bucket `<prefix>-<app>` only.
7. Create an age key pair for this app only: `age-keygen -o <app>-backup.txt`. The public key goes into `AGE_RECIPIENT` in `config/deploy.yml`.
8. In Infisical, create the project `<app>` with the environment `prod`. At `/`, add `DATABASE_URL`, `POSTGRES_PASSWORD`, `CLOUDFLARE_ORIGIN_CERT`, `CLOUDFLARE_ORIGIN_KEY`, `RCLONE_CONFIG_R2_ACCESS_KEY_ID`, `RCLONE_CONFIG_R2_SECRET_ACCESS_KEY` (the token of step 6), `HC_PING_URL` and `HC_DRILL_URL`.
9. Create the project `<app>-drill` with the environment `prod`. At `/`, add `AGE_IDENTITY`, the secret key line of step 7. Delete `<app>-backup.txt`.
10. Create the machine identity `<app>-deploy` with OIDC auth, as in platform step 12. Set the subject to `repo:OWNER@OWNER_ID/REPO@REPO_ID:ref:refs/heads/main` and the claim `job_workflow_ref` to `OWNER/slipway/.github/workflows/*@*`. Add it to the project `<app>` with the role Viewer, and to no other project.
11. Create the identity `<app>-drill` with the same subject and the claim `job_workflow_ref` set to `OWNER/slipway/.github/workflows/restore-drill.yml@*`. Add it to the project `<app>-drill` with the role Viewer, and to no other project.
12. In Healthchecks.io, create two checks: a daily backup check and a monthly drill check. Put their ping URLs in step 8.
13. In the service repo, set the GitHub variables `TS_CLIENT_ID` and `TS_AUDIENCE` (from step 5), `INFISICAL_IDENTITY_ID`, `INFISICAL_PROJECT`, `INFISICAL_DRILL_IDENTITY_ID` and `INFISICAL_DRILL_PROJECT`. Add no Actions secrets.
14. From a Slipway checkout, run `scripts/pin-slipway.sh <tag or SHA> <service repo>`. Read the diff.
15. Run it again with `--write`.
16. From the service repo, on a machine on the tailnet, boot the accessories once with Kamal 2.13.0. Kamal logs in to GHCR on the server before each boot, so it needs a token with `read:packages`. Log out after the boot, so that no long-lived token stays on the server.

    ```sh
    gh auth refresh -s read:packages
    export KAMAL_REGISTRY_PASSWORD="$(gh auth token)"
    infisical run --env=prod --projectId=<id of project <app>> -- kamal accessory boot db
    infisical run --env=prod --projectId=<id of project <app>> -- kamal accessory boot backup
    kamal registry logout
    ```

17. In the copied `deploy.yml`, set `first_deploy: true`. Merge to `main`. The ci workflow runs, then the deploy workflow.
18. In the next pull request, set `first_deploy: false`. Then a deploy stops when it cannot read the live SHA.
19. Run the `release-check` skill. The release counts only when `/version.json` shows the SHA and `/up` returns 200.
20. Run the restore-drill workflow by hand after the first nightly backup.
21. In UptimeRobot, add a check on `https://<app host>/up` every 5 minutes.

## Day-two operations

- Roll back: run the `rollback` workflow in the service repo on `main`, with the last good SHA and the app name as confirmation. It refuses to cross a migration that can break the old code.
- Restore a database: [docs/restore.md](docs/restore.md).
- Replace a server: [docs/host-replacement.md](docs/host-replacement.md).
- Rotate a secret: [docs/secret-rotation.md](docs/secret-rotation.md).
- Upgrade Slipway: run `scripts/pin-slipway.sh` with the new tag. It moves every pin, checks that the backup image exists and, when `gh` is installed and signed in, verifies its provenance.
- After a Kamal upgrade: run `kamal proxy reboot` once per server.

## What is not verified yet

These items need a live run on a throwaway server.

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
- Syft reading a private GHCR image with the credentials from `docker login`.
- The WAF and rate-limit rulesets on a real Free zone, where Cloudflare may already have a managed WAF ruleset.
- Zone-level Authenticated Origin Pulls. No Slipway origin verifies the certificate yet.

## Contributing and security

Read [CONTRIBUTING.md](CONTRIBUTING.md). Report a vulnerability as [SECURITY.md](SECURITY.md) describes.

## License

Apache License 2.0. See [LICENSE](LICENSE).
