# Replace, resize or remove a host

A broken server is replaced, never repaired. OpenTofu creates a new server from the same code. The new server joins the tailnet on first boot.

The tailnet auth key is single-use and expires one hour after it is made. A new server needs a new key. So you always replace the key and the server together.

Infrastructure changes run only through the infra workflow, in the GitHub environment `infra-apply`. A replacement does too. A laptop apply is a break-glass step for a time when GitHub Actions does not run. See [Break glass](#break-glass).

WARNING: Replacing or removing a server deletes its disk. The shared Postgres on it holds the database of every app on that server. All of them are lost. Take a fresh dump of each app first, or make sure that last night's dumps exist.

## One server change at a time

Four inputs of the infra workflow name a server. Each allows one step, in a manual run on `main`, the default branch. Set at most one per run. A run on another branch fails, a plan too.

| Input | What the run may do | What must be on `main` first |
|---|---|---|
| `unlock_server` | turn off the delete and rebuild protection | `delete_protection = false` for that server |
| `resize_server` | change the server type in place | the new `server_type` |
| `replace_server` | delete the server and its disk, and build a new one with a new tailnet key | nothing, but the server must be unlocked |
| `destroy_server` | delete the server and its disk for good | the entry removed from `servers`, after an unlock |

A pull request cannot name a server. When its change needs a named run, its plan passes with a warning, and the job summary names the input. After the merge, the apply of that push fails on purpose. Start the manual run right away. Each apply plans the whole environment, so every other infra apply fails until that run is done. The nightly drift check fails too.

The plan guard checks each named run. It refuses the run in these cases:

- The plan does not hold exactly one change of that kind for that name. The message lists the servers in the plan, so you can spot a typo.
- The server at that address has another name, or a `moved` block moves it in the same plan. Apply the move first, in a change of its own.
- A replacement or a delete names a server that is still locked.
- The plan also deletes a leftover server of an interrupted replacement. OpenTofu calls it `deposed`. Check that server by hand in the Hetzner console.

No input allows a change of `public_net`, `iso` or `rescue` on an existing server. The provider powers the server off or resets it for that.

So change one server at a time, and finish one step before you merge the next. A pull request that no single run can apply fails its plan, for example one that unlocks two servers.

A manual run applies everything on `main` that is not live yet, not only the step that it names. Read its plan first.

## Unlock a server

Hetzner refuses to delete a protected server. Every server is protected unless you say otherwise. Unlock it before you replace or remove it. A resize needs no unlock.

1. In the infra repo, open a pull request that sets `delete_protection = false` for the server in `servers`. Change nothing else. Its plan passes with a warning that names `unlock_server=<server>`.

   ```hcl
   "<server>" = { server_type = "<type>", location = "<location>", delete_protection = false }
   ```

2. Merge it. The apply of that push fails on purpose.

3. Right away, open Actions, then the `infra` workflow. Run it on `main` with `mode` set to `apply` and `unlock_server` set to `<server>`. If the environment `infra-apply` requires a reviewer, approve the run.

The unlock comes first, and the plan guard checks it. It refuses to replace or delete a server until both protections are off in the live state. A pull request that removes a locked server fails its plan. Without this check, Hetzner refuses the delete halfway through the apply, when the tailnet key can be gone already.

## Before you replace a server

1. For each app on the server, take a fresh dump.

   ```sh
   ssh deploy@<server> docker exec -e BACKUP_JITTER_SECONDS=0 <app>-backup /backup.sh
   ```

2. Write down each app on the server and its last live SHA. The `release-check` skill gives the SHA.

3. If the server runs the self-hosted Infisical, read [self-hosted-infisical.md](self-hosted-infisical.md) first. The workflows cannot read secrets until Infisical is back. Restore Infisical before the apps.

## Replace a server

1. Unlock the server as in [Unlock a server](#unlock-a-server).

2. In the infra repo, open Actions, then the `infra` workflow. Run it on `main` with `mode` set to `plan` and `replace_server` set to `<server>`.

3. Read the plan in the job log. It must replace exactly one tailnet key and one server, and update the DNS records that point at the server. If it changes anything else, stop.

4. In the Tailscale admin console, remove the old device `<server>`. If you skip this, the new server joins as `<server>-1`, and Kamal cannot find it. From now on, nobody reaches the old server over the tailnet.

5. Run the workflow again on `main`, with `mode` set to `apply` and the same `replace_server`. If the environment `infra-apply` requires a reviewer, approve the run.

   If the apply stops after the delete, run it again with the same `replace_server`. It makes a new key and the missing server. A normal apply refuses to build a server with the old key, because that key works only once.

6. Lock the new server. Open a pull request that removes `delete_protection = false` and merge it. The normal apply of that push turns the protection on. You do not have to wait for it. If the server runs the self-hosted Infisical, do this after Infisical is back, because the workflow reads its credentials there.

7. Wait until the server answers on the tailnet. First boot takes a few minutes.

   ```sh
   tailscale ping <server>
   ```

8. Check that cloud-init finished without errors.

   ```sh
   ssh deploy@<server> cloud-init status --long
   ```

9. From the infra repo, in `platform/`, boot the shared Postgres and the collector. Kamal logs in to GHCR on the server first, so give it a token with `read:packages`. Log out after the boot, so that no long-lived token stays on the server.

   ```sh
   export KAMAL_REGISTRY_PASSWORD="$(gh auth token)"
   infisical run --env=prod --projectId=<id of project slipway-platform> -- kamal accessory boot all -d <server>
   kamal registry logout
   ```

10. For each app, from a Slipway checkout, make its empty database and roles. If the app has its own `--statement-timeout`, `--idle-in-transaction-timeout` or `--connection-limit`, pass the same flags here. A run without them sets the defaults again.

    ```sh
    DOCKER_HOST=ssh://deploy@<server> infisical run --env=prod --projectId=<id of project <app>> -- scripts/app-database.sh <app>
    ```

11. For each app, from its repo, boot the proxy and the backup accessory.

    ```sh
    export KAMAL_REGISTRY_PASSWORD="$(gh auth token)"
    infisical run --env=prod --projectId=<id of project <app>> -- kamal proxy boot
    infisical run --env=prod --projectId=<id of project <app>> -- kamal accessory boot backup
    kamal registry logout
    ```

12. For each app, restore the dump. Use [restore.md](restore.md), section "If the whole server is gone".

13. For each app, deploy its last live SHA again. Re-run the last successful deploy workflow in the GitHub Actions tab.

14. For each app, run the `release-check` skill.

15. Run the restore drill workflow for each app.

## Resize a server

A resize keeps the disk and every database on it. It stops the server.

WARNING: The provider cuts the power of the server. It does not shut it down first. Every app on the server is down until it is back. Pick a quiet hour.

1. Take a fresh dump of each app on the server, as in [Before you replace a server](#before-you-replace-a-server), step 1.

2. If the new type has less memory, change the Postgres settings and the memory limits first. [design.md](design.md#how-many-apps-fit-on-one-server) has the values.

3. In the infra repo, open a pull request that changes `server_type` in `servers`. Change nothing else. Its plan passes with a warning that names `resize_server=<server>`. A new `location` is not a resize. It replaces the server.

4. Merge it. The apply of that push fails on purpose.

5. Run the `infra` workflow on `main` with `mode` set to `plan` and `resize_server` set to `<server>`. The plan must update that server in place.

6. Run it again with `mode` set to `apply` and the same `resize_server`. Do this soon, because other infra applies fail until then.

7. Check that the server runs. The provider powers it off, and it has no step of its own that powers it on again. If the server does not answer, open the Hetzner console and power it on.

   ```sh
   tailscale ping <server>
   ```

8. Check that every container is back.

   ```sh
   ssh deploy@<server> docker ps
   ```

9. For each app, run the `release-check` skill.

10. If the new type has more memory, raise the Postgres settings and the memory limits now. They take effect with `kamal accessory reboot db -d <server>`, which stops the database of every app on the server.

A resize to a type with a bigger disk grows the disk. Hetzner cannot shrink it again, so you cannot go back to a type with a smaller disk.

## Remove a server

1. Take a fresh dump of each app on the server.

2. Move or retire every app on the server, and merge that. [retire-an-app.md](retire-an-app.md) retires one. No runbook covers a move yet. A new `server` in `apps` moves the DNS record and the CI access at once, but not the database or the containers.

3. If the server runs the self-hosted Infisical, move that too, and change `infisical_server`.

4. Unlock the server as in [Unlock a server](#unlock-a-server). Keep its entry in `servers` until the unlock run is done.

5. Open a pull request that removes the entry from `servers`. Its plan passes with a warning that names `destroy_server=<server>`. If the plan fails because the server is still locked, go back to step 4.

6. Merge it. The apply of that push fails on purpose.

7. Run the `infra` workflow on `main` with `mode` set to `plan` and `destroy_server` set to `<server>`. The plan must delete that server, its firewall and its tailnet key, and update the tailnet policy. If it changes anything else, stop.

8. Run it again with `mode` set to `apply` and the same `destroy_server`.

9. In the Tailscale admin console, remove the old device `<server>`.

10. In the infra repo, delete `platform/config/deploy.<server>.yml`.

## Break glass

Use this only when GitHub Actions cannot run and a server must be replaced now. It skips the review that the environment `infra-apply` gives. The plan guard does not run by itself on a laptop, so you run it by hand.

1. Open an issue in the infra repo first. Write why the workflow cannot run.
2. On a machine on the tailnet, check out `main` of the infra repo. Go to `infra/envs/prod`. Check out Slipway too, at the commit that the infra repo pins.
3. As an Infisical admin, start a shell with the apply credentials: `infisical run --env=prod --projectId=<id of project slipway-infra-apply> -- bash`. In that shell, set the GitHub token if OpenTofu manages repo rules: `export GITHUB_TOKEN="$GITHUB_ADMIN_TOKEN"`. For the Tailscale provider, use a Tailscale API key in `TAILSCALE_API_KEY`, because a laptop has no GitHub OIDC token. Delete the API key afterwards.
4. Prepare the folder:

   ```sh
   tofu init -lockfile=readonly -backend-config=backend.hcl
   ```

5. Unlock the server. Set `delete_protection = false` for it in `terraform.tfvars`. Do not commit that. Plan, check and apply:

   ```sh
   tofu plan -out=tfplan
   tofu show -json tfplan | UNLOCK_SERVER=<server> <slipway checkout>/scripts/plan-guard.sh
   tofu apply tfplan
   ```

   Read the plan before you apply. If the guard refuses it, stop.

6. In the Tailscale admin console, remove the old device `<server>`.
7. Replace the server with the same three steps:

   ```sh
   tofu plan -out=tfplan \
     -replace='module.server["<server>"].tailscale_tailnet_key.this' \
     -replace='module.server["<server>"].hcloud_server.this'
   tofu show -json tfplan | REPLACE_SERVER=<server> <slipway checkout>/scripts/plan-guard.sh
   tofu apply tfplan
   ```

8. Lock the new server. Undo your edit of `terraform.tfvars`, then run `tofu plan -out=tfplan` and `tofu apply tfplan`. Delete `tfplan` and close the shell.
9. Go on with step 7 of [Replace a server](#replace-a-server).
10. When GitHub Actions runs again, run the infra workflow with `mode` set to `plan`. It must show no change. Close the issue with the plan log.

If the server that is gone runs your self-hosted Infisical, `infisical run` cannot help you. Make new provider tokens by hand. Take the state passphrase from your password manager.

## Notes

- DNS follows the new IPv4 address in the same apply, because each record reads the server address.
- The new server has a new SSH host key. Kamal and the drill read it over the tailnet.
- The new server boots with today's cloud-init and the operator key of today. An existing server keeps the ones it was born with.
- The new server gets the same tags. Each app's CI reaches it as soon as it joins.
- `platform-db` makes a new TLS certificate on its first boot. Apps use `sslmode=require`, so they need no change.
- Hetzner whole-disk backups belong to the old server. Hetzner deletes them with the server unless you convert one to a snapshot first.
