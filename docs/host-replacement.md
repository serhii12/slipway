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
| `resize_server` | change the server type in place, or turn the Hetzner backups off, which deletes the existing ones | the new `server_type`. The server module always keeps the backups on, so only a change of the module turns them off |
| `replace_server` | delete the server and its disk, and build a new one with a new tailnet key | nothing, but the server must be unlocked |
| `destroy_server` | delete the server and its disk for good | the entry removed from `servers`, after an unlock |

A pull request cannot name a server. When its change needs a named run, its plan passes with a warning, and the job summary names the input. After the merge, the apply of that push fails on purpose. Start the manual run right away. Each apply plans the whole environment, so every other infra apply fails until that run is done. The nightly drift check fails too.

The plan guard checks each named run. It refuses the run in these cases:

- The plan does not hold exactly one change of that kind for that name. The message lists the servers in the plan, so you can spot a typo.
- The server at that address has another name, or a `moved` block moves it in the same plan. Apply the move first, in a change of its own.
- An `import` block brings the server in with the same plan. Apply the import first, in a change of its own.
- A replacement or a delete names a server that is still locked. If the server is also tainted, read [A tainted server](#a-tainted-server).
- The new server would get another name than its address, or its cloud-init does not wait for the new key. A rename of an existing server is refused too.
- The plan also deletes a leftover server of an interrupted replacement. OpenTofu calls it `deposed`. Check that server by hand in the Hetzner console.

No input allows a change of `public_net`, `iso` or `rescue` on an existing server. The provider powers the server off or resets it for that.

So change one server at a time, and finish one step before you merge the next. A pull request that no single run can apply fails its plan, for example one that unlocks two servers.

A named run that passes says what it does, in the log and in the job summary. It gives the Hetzner ID of the server, for example "replace_server=prod-1 deletes server ID 99 and its disk, and creates a new server". Compare that ID with the one in the Hetzner console.

A manual run applies everything on `main` that is not live yet, not only the step that it names. Run it with `mode` set to `plan` first, and read the job summary and the plan. The apply makes its own plan after the approval, so approve it only when nothing changed since then.

## Check the state of the server

The steps depend on what exists at Hetzner now. Check it first, also when you think that you know.

1. Open the production project in the Hetzner console and look for `<server>`.
2. If it exists, look at its delete and rebuild protection. It is unlocked only when both are off.
3. Find your case. If you are not sure, stop and ask the owner.

| Case | Before the replacement | What the guard must print | After the replacement |
|---|---|---|---|
| (a) It exists and is locked | unlock it | `deletes server ID <id> and its disk, and creates a new server.` | lock the new server |
| (b) It exists and is unlocked | skip the unlock | the same line as in (a) | lock the new server, if the code still says `delete_protection = false` |
| (c) It is gone | skip the unlock. Do not add `delete_protection = false` | `creates the server. No server is deleted.` | nothing, if the code keeps the protection on. The new server is locked from the start |

A server that is gone cannot be unlocked. `unlock_server` finds 0 matching changes and refuses. `replace_server` works, and it also makes the new key.

If `delete_protection = false` is already in the code of a server that is gone, the new server starts unlocked. Then lock it as in (b).

If a plan replaces the server and nobody asked for that, the server can be tainted. Read [A tainted server](#a-tainted-server) before you go on.

## Unlock a server

Hetzner refuses to delete a protected server. Every server is protected unless you say otherwise. Unlock it before you replace or remove it. A resize needs no unlock.

1. If `main` has `delete_protection = false` for the server already, go to step 3. If not, open a pull request in the infra repo that sets it in `servers`. Change nothing else. Its plan passes with a warning that names `unlock_server=<server>`.

   ```hcl
   "<server>" = { server_type = "<type>", location = "<location>", delete_protection = false }
   ```

2. Merge it. The apply of that push fails on purpose.

3. Right away, open Actions, then the `infra` workflow. Run it on `main` with `mode` set to `apply` and `unlock_server` set to `<server>`. If the environment `infra-apply` requires a reviewer, approve the run.

The unlock comes first, and the plan guard checks it. It refuses to replace or delete a server until both protections are off in the live state. A pull request that removes a locked server fails its plan. Without this check, Hetzner refuses the delete halfway through the apply, when the tailnet key can be gone already.

## Before you replace a server

1. For each app on the server, take a fresh dump. If the server is gone or does not answer, use the newest dump in each bucket.

   ```sh
   ssh deploy@<server> docker exec -e BACKUP_JITTER_SECONDS=0 <app>-backup /backup.sh
   ```

2. Write down each app on the server and its last live SHA. The `release-check` skill gives the SHA.

3. If the server runs the self-hosted Infisical, stop here. Use [Replace the server of a self-hosted Infisical](#replace-the-server-of-a-self-hosted-infisical). The normal procedure fails halfway for that server.

## Replace a server

Do not use this for the server that runs the self-hosted Infisical. Step 4 cuts the workflow off from its own credentials. Use [Replace the server of a self-hosted Infisical](#replace-the-server-of-a-self-hosted-infisical).

1. Find your case in [Check the state of the server](#check-the-state-of-the-server). In case (a), unlock the server as in [Unlock a server](#unlock-a-server). In cases (b) and (c), go to step 2.

2. In the infra repo, open Actions, then the `infra` workflow. Run it on `main` with `mode` set to `plan` and `replace_server` set to `<server>`.

3. Read the job summary and the plan in the job log. It must replace exactly one tailnet key, and update the DNS records that point at the server. It must also change exactly one server:
   - Cases (a) and (b): the plan replaces the server. Compare the server ID in the summary with the Hetzner console and write it down.
   - Case (c): the plan creates the server, and the summary says "creates the server. No server is deleted." If it names a server ID, stop. The server still exists.

   If the plan changes anything else, stop.

4. Stop and ask the owner before you go on. This step cuts off the old server, and the next one deletes its disk. Then, in the Tailscale admin console, remove the old device `<server>`. If you skip this, the new server joins as `<server>-1`, and Kamal cannot find it. From now on, nobody reaches the old server over the tailnet.

5. Only with the owner's OK from step 4, run the workflow again on `main`, with `mode` set to `apply` and the same `replace_server`. If the environment `infra-apply` requires a reviewer, approve the run.

   If the apply fails, do not run it again yet. Use [Retry a failed replacement](#retry-a-failed-replacement).

6. Lock the new server, if `main` still has `delete_protection = false` for it. If not, skip this step. Open a pull request that removes `delete_protection = false` and merge it. The normal apply of that push turns the protection on. You do not have to wait for it.

7. Wait until the server answers on the tailnet. First boot takes a few minutes.

   ```sh
   tailscale ping <server>
   ```

8. Check that cloud-init finished without errors.

   ```sh
   ssh deploy@<server> cloud-init status --long
   ```

   If `ssh` says that the host key changed, it still knows the old server. Run `ssh-keygen -R <server>` and try again.

9. From the infra repo, in `platform/`, boot the shared Postgres and the collector. Kamal logs in to GHCR on the server first, so give it a token with `read:packages`. Log out after the boot, so that no long-lived token stays on the server.

   ```sh
   export KAMAL_REGISTRY_PASSWORD="$(gh auth token)"
   infisical run --env=prod --projectId=<id of project slipway-platform> -- kamal accessory boot all -d <server>
   kamal registry logout -d <server>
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

13. For each app, deploy its last live SHA again. In the service repo, open Actions, then the `deploy` workflow. Run it on `main` with `sha` set to that SHA and `first_deploy` set to `true`. The new server cannot answer `/version.json` yet, so a run without `first_deploy` stops.

14. For each app, run the `release-check` skill.

15. Run the restore drill workflow for each app.

## Retry a failed replacement

WARNING: The failed run may have made the new server already. A second run with the same `replace_server` then deletes that new server and its disk.

1. Open the Hetzner console and look for `<server>`. Compare its ID with the one that you wrote down.
2. Find your case.
   - A server with a new ID exists. The failed run made the new server. Do not use `replace_server` again, and do not unlock the new server to get there. Go to step 4.
   - The server with the old ID exists. The delete did not happen. Go to step 3.
   - No server exists. The old server is gone and the new one is missing. Go to step 3.
3. Run the `infra` workflow on `main` with `mode` set to `plan` and the same `replace_server`. Do not start an apply yet. Read the job summary.
   - "creates the server. No server is deleted." Run the apply with the same `replace_server`. The plan also replaces the tailnet key, or creates it if the failed run deleted it. The old key works only once.
   - "deletes server ID ..." with the old ID. Stop and ask the owner, then run the apply with the same `replace_server`.
   - "deletes server ID ..." with any other ID. Stop. The new server exists already. Go to step 4.
   - "the server is still locked". The new server exists already, and it is locked. Do not unlock it. Go to step 4.
   - Any other refusal. Read it. For a tainted server, read [A tainted server](#a-tainted-server).
4. Run the workflow with `mode` set to `plan` and no server name. If it passes, run the apply with no server name. That finishes the rest and deletes no server. If it names `replace_server`, stop and ask the owner.
5. Go on with step 6 of [Replace a server](#replace-a-server).

### Two servers missing at once

This is rare. Two servers are gone, but their tailnet keys are still in the state. The guard refuses each retry with one name, because the plan would build the other server with its used key.

1. Stop and ask the owner. This is a [break-glass](#break-glass) step.
2. Do steps 1 to 4 of [Break glass](#break-glass).
3. Plan both new keys at once. Do not pass `-replace` for a server.

   ```sh
   tofu plan -out=tfplan \
     -replace='module.server["<server 1>"].tailscale_tailnet_key.this' \
     -replace='module.server["<server 2>"].tailscale_tailnet_key.this'
   ```

4. Read the plan. It must create both servers and delete none.
5. Run the guard with no server name.

   ```sh
   tofu show -json tfplan | <slipway checkout>/scripts/plan-guard.sh
   ```

6. Read its output. It must say "The plan harms no protected resource that was not named." If it says "Plan refused", stop. Do not apply the plan.
7. In the Tailscale admin console, remove the old devices of both servers.
8. Apply the plan that you checked.

   ```sh
   tofu apply tfplan
   ```

9. For each server, go on with step 6 of [Replace a server](#replace-a-server).
10. Delete `tfplan`, close the shell, and delete the Tailscale API key if you made one. Close the issue with the plan log.

## A tainted server

OpenTofu marks a server as tainted when its create failed after Hetzner made it, or when someone ran `tofu taint`. Every plan then replaces the server, whatever the code says. The mark is in the state only. It does not say that the server is broken.

A tainted server that is still locked is a dead end for the workflow. `unlock_server` needs a plan that only unlocks, and every plan replaces. `replace_server` refuses a locked server. The way out is a state change by hand.

WARNING: Do not turn the protection off in the Hetzner console to get past the guard. The next named replacement would then delete the disk.

1. Stop and ask the owner. Say which server it is, and which apps have a database on it.
2. Check the server. Look at it in the Hetzner console and run `tailscale ping <server>`. If it answers, take a fresh dump of each app on it, as in [Before you replace a server](#before-you-replace-a-server). If it does not answer, tell the owner before you go on.
3. Do steps 1 to 4 of [Break glass](#break-glass). The issue says that the server is tainted.
4. Remove the mark. This changes the state and nothing at Hetzner.

   ```sh
   tofu untaint 'module.server["<server>"].hcloud_server.this'
   ```

5. Close the shell. Run the `infra` workflow on `main` with `mode` set to `plan`. It must not replace the server any more.
6. If the server is healthy, keep it. If you still want to replace it, start at [Check the state of the server](#check-the-state-of-the-server).
7. Delete the Tailscale API key if you made one. Close the issue with the plan log.

A tainted server that is already unlocked can go through `replace_server`. That deletes its disk. If the server is healthy, use the steps above instead.

## Replace the server of a self-hosted Infisical

The infra workflow reads its credentials from Infisical on this server. When the old device leaves the tailnet, the next run cannot fetch them. So the replacement runs from a laptop, with credentials that do not depend on this server.

1. Stop and ask the owner before you start. No workflow can deploy, roll back or plan until Infisical is back.
2. Find your case in [Check the state of the server](#check-the-state-of-the-server).
3. In cases (a) and (b), take a fresh dump of Infisical. In case (c), or if the server does not answer, use the newest dump in the bucket.

   ```sh
   ssh deploy@<server> docker exec -e BACKUP_JITTER_SECONDS=0 infisical-backup /backup.sh
   ```

4. Check that your password manager holds every value in the list under [Backups](self-hosted-infisical.md#backups). Without `ENCRYPTION_KEY`, the dump gives no secret back.
5. In case (a), if Infisical still runs, unlock the server now as in [Unlock a server](#unlock-a-server). If it does not run, step 9 unlocks it. In cases (b) and (c), go to step 6.
6. Do steps 1 and 2 of [Break glass](#break-glass).
7. Start a new shell with `bash`, and set the apply credentials in it. Do not use `infisical run`. Take the values from your password manager, or make new provider tokens by hand. Set `HCLOUD_TOKEN`, `CLOUDFLARE_API_TOKEN`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `TF_VAR_state_passphrase` and `TAILSCALE_API_KEY`. Set `GITHUB_TOKEN` if OpenTofu manages repo rules. Set every other `TF_VAR_` value of the project `slipway-infra-apply` too, or the plan removes what it configures. Then run `set -eo pipefail`, as in step 3 of [Break glass](#break-glass).
8. Prepare the folder:

   ```sh
   tofu init -lockfile=readonly -backend-config=backend.hcl
   ```

9. If the server is still locked, do [Unlock by hand](#unlock-by-hand). In case (c), do not.
10. Do [Replace by hand](#replace-by-hand). Its plan proves that the credentials work while the old server is still there. Run each plan and apply in such a shell, not in the workflow.
11. Wait for the server and check cloud-init, as in steps 7 and 8 of [Replace a server](#replace-a-server).
12. Recover Infisical with [Restore Infisical on an empty server](self-hosted-infisical.md#restore-infisical-on-an-empty-server).
13. If you unlocked the server by hand, undo your edit of `terraform.tfvars`. Run the `infra` workflow with `mode` set to `plan`. It must read its credentials. It may show only that the server gets locked, if you unlocked it by hand.
14. Lock the new server. Go by what `main` says now, not by how you unlocked the server.
    - `main` has `delete_protection = false` for the server: open a pull request that removes it and merge it. The apply of that push locks the server.
    - `main` does not have it: run the workflow with `mode` set to `apply` and no server name. It locks the server if it is unlocked, and changes nothing if not.

    Then check in the Hetzner console that delete and rebuild protection are both on.
15. Delete `tfplan`, close the shell, and delete the Tailscale API key and every token that you made for this. Close the issue with the plan log.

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

Use this only when GitHub Actions cannot run and a server must be replaced now, or when another section of this page sends you here. Stop and ask the owner first. It skips the review that the environment `infra-apply` gives. The plan guard does not run by itself on a laptop, so you run it by hand.

1. Open an issue in the infra repo first. Write why the workflow cannot run.
2. On a machine on the tailnet, check out `main` of the infra repo. Go to `infra/envs/prod`. Check out Slipway too, at the commit that the infra repo pins.
3. As an Infisical admin, start a shell with the apply credentials: `infisical run --env=prod --projectId=<id of project slipway-infra-apply> -- bash`. In that shell, set the GitHub token if OpenTofu manages repo rules: `export GITHUB_TOKEN="$GITHUB_ADMIN_TOKEN"`. For the Tailscale provider, use a Tailscale API key in `TAILSCALE_API_KEY`, because a laptop has no GitHub OIDC token. Delete the API key afterwards. Last, make the shell stop on an error:

   ```sh
   set -eo pipefail
   ```

   From now on, the shell closes when a command fails, also when the guard refuses a plan. A later paste then lands in your old shell, which has no credentials. To go on after that, start a new shell as in this step.
4. Prepare the folder:

   ```sh
   tofu init -lockfile=readonly -backend-config=backend.hcl
   ```

5. Find your case in [Check the state of the server](#check-the-state-of-the-server), then do only these sections, in this order:
   - (a) It exists and is locked: [Unlock by hand](#unlock-by-hand), [Replace by hand](#replace-by-hand), [Lock by hand](#lock-by-hand).
   - (b) It exists and is unlocked: [Replace by hand](#replace-by-hand). Then [Lock by hand](#lock-by-hand), if `terraform.tfvars` has `delete_protection = false` for it.
   - (c) It is gone: [Replace by hand](#replace-by-hand). Do not turn the protection off in `terraform.tfvars`. If it has `delete_protection = false` for the server already, do [Lock by hand](#lock-by-hand) after that.
6. Delete `tfplan` and close the shell. Go on with step 7 of [Replace a server](#replace-a-server).
7. When GitHub Actions runs again, run the infra workflow with `mode` set to `plan`. It must show no change. Delete the Tailscale API key if you made one. Close the issue with the plan log.

If the server runs your self-hosted Infisical, `infisical run` cannot help you. Use [Replace the server of a self-hosted Infisical](#replace-the-server-of-a-self-hosted-infisical).

Paste one block at a time, and never paste the guard and the apply together. Read the output of the guard before you go on.

### Unlock by hand

Only for a server that exists and is locked.

1. Set `delete_protection = false` for the server in `terraform.tfvars`. Do not commit that.
2. Plan, and read the plan. It must update that server only.

   ```sh
   tofu plan -out=tfplan
   ```

3. Run the guard.

   ```sh
   tofu show -json tfplan | UNLOCK_SERVER=<server> <slipway checkout>/scripts/plan-guard.sh
   ```

4. Read its output. It must say that `unlock_server=<server>` turns off the protection, with the server ID from the Hetzner console. If it says "Plan refused", stop. Do not apply the plan.
5. Apply the plan that you checked.

   ```sh
   tofu apply tfplan
   ```

### Replace by hand

1. Plan a new key and a new server. The same command works when the server is gone.

   ```sh
   tofu plan -out=tfplan \
     -replace='module.server["<server>"].tailscale_tailnet_key.this' \
     -replace='module.server["<server>"].hcloud_server.this'
   ```

2. Read the plan. It must replace one tailnet key, or create it if a failed run deleted it. It must replace or create one server, and update the DNS records that point at the server, if it has any. If it changes anything else, stop.
3. Run the guard.

   ```sh
   tofu show -json tfplan | REPLACE_SERVER=<server> <slipway checkout>/scripts/plan-guard.sh
   ```

4. Read its output. If it says "Plan refused", stop. Do not apply the plan.
   - Cases (a) and (b): it must say "deletes server ID <id> and its disk, and creates a new server." Compare the ID with the Hetzner console and write it down.
   - Case (c): it must say "creates the server. No server is deleted." If it names a server ID, stop. The server still exists.
5. Check that you have a dump of every database on the server, as in step 1 of [Before you replace a server](#before-you-replace-a-server). Then stop and ask the owner before you go on. The next steps cut off the old server and delete its disk.
6. In the Tailscale admin console, remove the old device `<server>`.
7. Apply the plan that you checked.

   ```sh
   tofu apply tfplan
   ```

If the apply fails, the shell closes. Do not apply again yet, because the new server can exist already. Look for `<server>` in the Hetzner console and compare its ID with the one that you wrote down. Start a new shell with the credentials and run `set -eo pipefail`. Do steps 1 to 4 again and compare the output of the guard:

- "creates the server. No server is deleted." The old server is gone and the new one is missing. Go on with step 5.
- "deletes server ID ..." with the ID that you wrote down. The delete did not happen. Go on with step 5.
- "deletes server ID ..." with any other ID, or in case (c). The new server exists already. Do not apply this plan. Do steps 2 to 5 of [Lock by hand](#lock-by-hand) with the `terraform.tfvars` that you have now. Here the plan may also update the DNS records. It must not replace or delete a server. If it does, or if the guard refuses it, stop and ask the owner.
- "Plan refused", with "the server is still locked". The new server exists already, and it is locked. Do not unlock it, and do not apply this plan. Do steps 2 to 5 of [Lock by hand](#lock-by-hand), as in the case above.
- Any other "Plan refused". Stop and ask the owner.

### Lock by hand

Only when `terraform.tfvars` has `delete_protection = false` for the server.

1. Remove `delete_protection = false` for the server from `terraform.tfvars`. If it is on `main` too, remove it there with a pull request.
2. Plan, and read the plan. It must update that server only.

   ```sh
   tofu plan -out=tfplan
   ```

3. Run the guard with no server name.

   ```sh
   tofu show -json tfplan | <slipway checkout>/scripts/plan-guard.sh
   ```

4. Read its output. It must say "The plan harms no protected resource that was not named." If it says "Plan refused", stop. Do not apply the plan.
5. Apply the plan that you checked.

   ```sh
   tofu apply tfplan
   ```

### If Tailscale is down

Use this path when Tailscale SSH does not answer and you must reach a live server directly. No step here has run on a real account yet.

WARNING: Adding a firewall rule changes a live account. Stop and ask the owner before you start. Never open port 22 to `0.0.0.0/0` or `::/0`.

1. Stop and ask the owner for approval to open TCP port 22 to your single IP address in Hetzner.
2. Find your current public IPv4 or IPv6 address.
3. In the Hetzner Cloud console, open the firewall attached to the server. Add one temporary inbound rule for TCP port 22 from your single IP only (`/32` for IPv4 or `/128` for IPv6).
4. Connect with OpenSSH as `deploy` using the operator private key. OpenSSH allows `deploy` only, with no password login and no `sudo`.

   ```sh
   ssh -i <operator-private-key> deploy@<server-public-ip>
   ```

5. Inspect the server and fix what broke. If you need root because `tailscaled` is down, stop and ask the owner before using the Hetzner Cloud web console or rescue system.
6. Remove the temporary TCP port 22 rule from the Hetzner firewall as soon as you finish.
7. Run the `infra` workflow with `mode` set to `plan`. The plan must show no firewall drift.

## Notes

- DNS follows the new IPv4 address in the same apply, because each record reads the server address.
- The new server has a new SSH host key. Kamal and the drill read it over the tailnet.
- The new server boots with today's cloud-init and the operator key of today. An existing server keeps the ones it was born with.
- The new server gets the same tags. Each app's CI reaches it as soon as it joins.
- `platform-db` makes a new TLS certificate on its first boot. Apps use `sslmode=require`, so they need no change.
- Hetzner whole-disk backups belong to the old server. Hetzner deletes them with the server unless you convert one to a snapshot first.
