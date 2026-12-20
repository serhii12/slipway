# Replace a host

A broken server is replaced, never repaired. OpenTofu creates a new server from the same code. The new server joins the tailnet on first boot.

The tailnet auth key is single-use and expires one hour after it is made. A new server needs a new key. So you always replace the key and the server together.

WARNING: Replacing a server deletes its disk. Every database on it is lost. Take a fresh dump of each app first, or make sure that last night's dump exists.

## Before you start

1. For each app on the server, take a fresh dump.

   ```sh
   DOCKER_HOST=ssh://deploy@<server> docker exec <app>-backup /backup.sh
   ```

2. Write down each app on the server and its last live SHA. The `release-check` skill gives the SHA.

3. In the Tailscale admin console, remove the old device `<server>`. If you skip this, the new server joins as `<server>-1`, and Kamal cannot find it.

## Procedure

Run these steps in your private infra repo, in `infra/envs/prod`. They need the apply credentials. Load them with `infisical run --env=prod --projectId=<id of project slipway-infra-apply> -- <command>`.

1. Plan the replacement and read the plan. It must replace exactly one tailnet key and one server, and update the DNS records that point at it.

   ```sh
   tofu plan \
     -replace='module.server["<server>"].tailscale_tailnet_key.this' \
     -replace='module.server["<server>"].hcloud_server.this'
   ```

2. Apply the same replacement.

   ```sh
   tofu apply \
     -replace='module.server["<server>"].tailscale_tailnet_key.this' \
     -replace='module.server["<server>"].hcloud_server.this'
   ```

3. Wait until the server answers on the tailnet. First boot takes a few minutes.

   ```sh
   tailscale ping <server>
   ```

4. Check that cloud-init finished without errors.

   ```sh
   ssh deploy@<server> cloud-init status --long
   ```

5. For each app, from its repo, boot the proxy and the accessories. Kamal logs in to GHCR on the server first, so give it a token with `read:packages`. Log out after the boot, so that no long-lived token stays on the server.

   ```sh
   export KAMAL_REGISTRY_PASSWORD="$(gh auth token)"
   infisical run --env=prod --projectId=<id of project <app>> -- kamal proxy boot
   infisical run --env=prod --projectId=<id of project <app>> -- kamal accessory boot db
   infisical run --env=prod --projectId=<id of project <app>> -- kamal accessory boot backup
   kamal registry logout
   ```

6. For each app, restore the dump. Use [restore.md](restore.md). The database is empty, so you can restore straight into it.

7. For each app, deploy its last live SHA again. Re-run the last successful deploy workflow in the GitHub Actions tab.

8. For each app, run the `release-check` skill.

9. Run the restore drill workflow for each app.

## Notes

- DNS follows the new IPv4 address in the same apply, because each record reads the server address.
- The new server has a new SSH host key. Kamal and the drill read it over the tailnet.
- The new server gets the same tags. Each app's CI reaches it as soon as it joins.
- Hetzner whole-disk backups belong to the old server. Hetzner deletes them with the server unless you convert one to a snapshot first.
