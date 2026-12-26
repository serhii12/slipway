# End-to-end pass on a local machine

`run.sh` runs the whole deploy kit once against a throwaway OrbStack machine. It needs no account. It takes about 3 minutes.

## Run it

1. Install OrbStack and OpenTofu.
2. From the repo root, run:

   ```sh
   tests/e2e/run.sh
   ```

3. Read each `ok`, `BUG` and `FAIL` line. `BUG` marks a known fault that the pass works around. `FAIL` stops the pass.
4. Delete the machine and the containers with the commands that the script prints. The script never deletes an earlier run. It stops and prints the same commands.

## What it does

1. Renders `infra/modules/hetzner-server/cloud-init.yaml` with OpenTofu and boots Ubuntu 24.04 with it.
2. Boots `templates/platform` with the Kamal version of `kamal/Gemfile.lock`.
3. Renders `templates/service` for two sample apps from `app/`.
4. Runs the `run:` blocks of `deploy.yml`, `rollback.yml` and `restore-drill.yml`. `step.rb` reads each block by its step name, so the pass tests the code in the checkout. If you rename a step, change its name in `pass.sh` too.
5. Checks a first deploy, an image without the service label, a second deploy, a stale deploy, a rollback, a backup, a drill, a restore, a second app and the login rules between the two apps.

## What stands in for what

| Real | Here |
|---|---|
| Hetzner server | OrbStack machine `slipway-e2e`, isolated, host name `prod-1` |
| Tailscale SSH | OpenSSH with a throwaway key |
| GitHub runner | container `slipway-e2e-runner` with its own Docker daemon |
| GHCR | container `slipway-e2e-registry` with TLS and a password |
| R2 | container `slipway-e2e-s3`, which runs `rclone serve s3` |
| Healthchecks.io, OTLP backend | container `slipway-e2e-pings` |
| Infisical | env files in the work folder |
| Cloudflare Origin CA and DNS | a throwaway CA and host entries |
| `gh api .../compare` | `gh` in this folder, from local git |

## Where it differs from the documents

- It removes the two `tailscale` lines that need a tailnet from cloud-init, and adds `openssh-server`.
- It renames `.kamal/secrets` of the platform to `secrets-common`. Kamal reads only that name and `secrets.<server>` when a destination is set.
- The app URLs have `uselibpqcompat=true`, because node-postgres reads `sslmode=require` as `verify-full`.
- The restore stops the app with `docker stop`, not `kamal app stop`, which removes the app from the proxy and its maintenance page. It boots with the secrets and `--version`.

## What it does not cover

- Tailscale, GitHub OIDC, Infisical, attestations, the SBOM, GHCR permissions, R2 locks, Cloudflare and the Hetzner firewall.
- The step that looks for an existing image, because it speaks to GHCR.
- amd64, when the Mac is arm64.
- Large databases. The sample has 1,000 rows, so the times say nothing about yours.
