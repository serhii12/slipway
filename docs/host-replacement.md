# Replace a host

A broken server is replaced, never repaired. OpenTofu creates a new server from the same code. The new server joins the tailnet on first boot.

The tailnet auth key is single-use and expires one hour after it is made. A new server needs a new key. So you always replace the key and the server together.

Infrastructure changes run only through the infra workflow, in the GitHub environment `infra-apply`. A replacement does too. A laptop apply is a break-glass step for a time when GitHub Actions does not run. See [Break glass](#break-glass).

WARNING: Replacing a server deletes its disk. The shared Postgres on it holds the database of every app on that server. All of them are lost. Take a fresh dump of each app first, or make sure that last night's dumps exist.

## Before you start

1. For each app on the server, take a fresh dump.

   ```sh
   ssh deploy@<server> docker exec -e BACKUP_JITTER_SECONDS=0 <app>-backup /backup.sh
   ```

2. Write down each app on the server and its last live SHA. The `release-check` skill gives the SHA.

3. In the Tailscale admin console, remove the old device `<server>`. If you skip this, the new server joins as `<server>-1`, and Kamal cannot find it.

4. If the server runs the self-hosted Infisical, read [self-hosted-infisical.md](self-hosted-infisical.md) first. The workflows cannot read secrets until Infisical is back. Restore Infisical before the apps.

## Procedure

1. In the infra repo, open Actions, then the `infra` workflow. Run it on `main` with `mode` set to `plan` and `replace_server` set to `<server>`.

2. Read the plan in the job log. It must replace exactly one tailnet key and one server, and update the DNS records that point at the server. If it changes anything else, stop.

3. Run the workflow again on `main`, with `mode` set to `apply` and the same `replace_server`. If the environment `infra-apply` requires a reviewer, approve the run.

4. Wait until the server answers on the tailnet. First boot takes a few minutes.

   ```sh
   tailscale ping <server>
   ```

5. Check that cloud-init finished without errors.

   ```sh
   ssh deploy@<server> cloud-init status --long
   ```

6. From the infra repo, in `platform/`, boot the shared Postgres and the collector. Kamal logs in to GHCR on the server first, so give it a token with `read:packages`. Log out after the boot, so that no long-lived token stays on the server.

   ```sh
   export KAMAL_REGISTRY_PASSWORD="$(gh auth token)"
   infisical run --env=prod --projectId=<id of project slipway-platform> -- kamal accessory boot all -d <server>
   kamal registry logout
   ```

7. For each app, from a Slipway checkout, make its empty database and roles. If the app has its own `--statement-timeout`, `--idle-in-transaction-timeout` or `--connection-limit`, pass the same flags here. A run without them sets the defaults again.

   ```sh
   DOCKER_HOST=ssh://deploy@<server> infisical run --env=prod --projectId=<id of project <app>> -- scripts/app-database.sh <app>
   ```

8. For each app, from its repo, boot the proxy and the backup accessory.

   ```sh
   export KAMAL_REGISTRY_PASSWORD="$(gh auth token)"
   infisical run --env=prod --projectId=<id of project <app>> -- kamal proxy boot
   infisical run --env=prod --projectId=<id of project <app>> -- kamal accessory boot backup
   kamal registry logout
   ```

9. For each app, restore the dump. Use [restore.md](restore.md), section "If the whole server is gone".

10. For each app, deploy its last live SHA again. Re-run the last successful deploy workflow in the GitHub Actions tab.

11. For each app, run the `release-check` skill.

12. Run the restore drill workflow for each app.

## Break glass

Use this only when GitHub Actions cannot run and a server must be replaced now. It skips the review that the environment `infra-apply` gives.

1. Open an issue in the infra repo first. Write why the workflow cannot run.
2. On a machine on the tailnet, check out `main` of the infra repo. Go to `infra/envs/prod`.
3. Load the apply credentials as an Infisical admin: `infisical run --env=prod --projectId=<id of project slipway-infra-apply> -- <command>`. For the Tailscale provider, use a Tailscale API key in `TAILSCALE_API_KEY`, because a laptop has no GitHub OIDC token. Delete the API key afterwards.
4. Run the same plan as the workflow and read it:

   ```sh
   tofu plan \
     -replace='module.server["<server>"].tailscale_tailnet_key.this' \
     -replace='module.server["<server>"].hcloud_server.this'
   ```

5. Run `tofu apply` with the same two `-replace` flags.
6. Go on with step 4 of the procedure.
7. When GitHub Actions runs again, run the infra workflow with `mode` set to `plan`. It must show no change. Close the issue with the plan log.

## Notes

- DNS follows the new IPv4 address in the same apply, because each record reads the server address.
- The new server has a new SSH host key. Kamal and the drill read it over the tailnet.
- The new server gets the same tags. Each app's CI reaches it as soon as it joins.
- `platform-db` makes a new TLS certificate on its first boot. Apps use `sslmode=require`, so they need no change.
- Hetzner whole-disk backups belong to the old server. Hetzner deletes them with the server unless you convert one to a snapshot first.
