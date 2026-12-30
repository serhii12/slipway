# Set up the platform once

Do these steps once per platform. `scripts/pin-slipway.sh`, `scripts/check-pins.sh`, `scripts/new-app.sh` and `scripts/rollback-guard.sh` need bash 4 or newer. On macOS, run `brew install bash`. The infra code needs OpenTofu 1.12 or newer. The infra workflow installs its own. Keep the filled-in infra files in a private repo. Account IDs are not secrets, but they map your setup.

1. Create two Cloudflare accounts: one serves traffic, one holds backups and OpenTofu state.
2. Create a Hetzner project for production only.
3. Fork or create the Slipway repo as a public repo. Service repos check out its Kamal lockfile with their own token, and servers pull its backup image without a login.
4. Run the `backup-image` workflow on `main` of the Slipway repo. GHCR makes a new package private, and the repo's visibility does not carry over. Open the package `<slipway repo>-backup`, then set its visibility to Public.
5. Create a private infra repo. In its settings, create the environment `infra-apply`. Set its deployment branches to `main` only. In a private repo, this needs GitHub Pro, Team or Enterprise. GitHub Free has no environments there.
6. Read the IDs of the infra repo as in [Find the OIDC subject of a repo](oidc-subjects.md).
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
23. In Cloudflare, create one Origin CA certificate per app host (recommended), or one certificate for your zone. One certificate per host keeps each app's TLS key separate. A shared zone certificate exposes every app's origin TLS if one app leaks. Keep the certificate and key for each app's Infisical project. See [design.md](design.md#apps-on-one-zone-share-one-tls-key).
24. In Infisical, create the project `slipway-platform` with the environment `prod`. At `/`, add `POSTGRES_PASSWORD` (`openssl rand -hex 32`), `OTEL_BACKEND_USER` and `OTEL_BACKEND_TOKEN`. Add no machine identity to it. Only people read it.
25. Copy `templates/platform/` into the infra repo as `platform/`. Replace `<owner>`. Set `OTEL_BACKEND_ENDPOINT`. For each server, copy `config/deploy.prod-1.yml` to `config/deploy.<server>.yml` and set the host. If the server has less than 16 GB of memory, change the Postgres settings and limits as the table in [design.md](design.md#how-many-apps-fit-on-one-server) shows.
26. For each server, from `platform/` on a machine on the tailnet, boot the shared Postgres and the collector:

    ```sh
    export KAMAL_REGISTRY_PASSWORD="$(gh auth token)"
    infisical run --env=prod --projectId=<id of project slipway-platform> -- kamal accessory boot all -d <server>
    kamal registry logout -d <server>
    ```

Infisical Free allows 5 identities, and human users count. Slipway needs 2 for the infra repo and 2 for each app. So Free holds you and one app. Before you add the second app, move to a self-hosted Infisical with [self-hosted-infisical.md](self-hosted-infisical.md). On Infisical Pro, every identity costs $20 to $23 a month.
