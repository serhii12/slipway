# Cut off or retire an app

Two procedures. The first closes an app's CI at once, when its repo leaks or misbehaves. The app keeps running. The second retires an app for good and keeps its backups.

Do not remove an app from `apps` in an emergency. That deletes its DNS record, so the app goes offline, and OpenTofu forgets its backup bucket.

No step here has run against a live account yet. Each step that changes something says "Not run live". The tests cover only what OpenTofu plans.

## Cut off an app's CI in an emergency

`ci_enabled: false` alone is not enough. It removes the app's Tailscale identity and its access in the tailnet policy. It does not stop GitHub Actions, it does not revoke auth keys that the identity already made, and it does not close Infisical or R2.

1. In the service repo, turn GitHub Actions off, then cancel every run that is in progress. Not run live.

   ```sh
   gh api -X PUT repos/<owner>/<service-repo>/actions/permissions -F enabled=false
   gh run list --repo <owner>/<service-repo> --status in_progress
   gh run cancel <run id> --repo <owner>/<service-repo>
   ```

2. In Infisical, delete the machine identities `<app>-deploy` and `<app>-drill`. The first reads every secret of the app. The second reads the age key that decrypts its dumps. Not run live.

3. In the Tailscale admin console, open the Trust credentials page and revoke the credential `slipway CI <app>`. This closes the tailnet faster than a pull request. The next apply makes a new one, unless step 5 is merged. Not run live.

4. In the same console, revoke every auth key with the tag `tag:ci-<app>`, then remove every device with that tag. Tailscale does not revoke auth keys together with [the credential that made them](https://tailscale.com/kb/1623/trust-credentials). A workflow can make a long-lived key. Not run live.

5. In the infra repo, set `"ci_enabled": false` for the app in `apps.auto.tfvars.json` and open a pull request. The plan may delete the app's Tailscale identity and must update the tailnet policy. It must not touch the DNS record or the bucket. Merge it. The normal apply does it, with no input. Not run live.

   If a server change on `main` still waits for its manual run, this apply fails too. Do that run first, or revert that change.

6. Look at the auth keys and devices once more. Remove what appeared since step 4. Not run live.

7. In Cloudflare, delete the app's R2 token if it may have leaked. The nightly backup fails until the app has a new token. A thief with the token can read and add dumps. The bucket lock keeps each dump for 35 days, and that token cannot change the lock. When the app gets a new token, follow [The R2 backup token](secret-rotation.md#the-r2-backup-token), because the backup container keeps the old one until a reboot. Not run live.

8. List what the CI could reach, and treat all of it as leaked.
   - Every secret in the Infisical projects `<app>` and `<app>-drill`. Rotate them with [secret-rotation.md](secret-rotation.md). The Cloudflare origin certificate can be shared with other apps of the zone.
   - The whole server. The `deploy` user is in the `docker` group, which is root there. That includes every other app on the server and the platform secrets. If someone used that access, replace the server with [host-replacement.md](host-replacement.md).

9. Run the `release-check` skill. It shows which commit is live. The app still serves, and nothing can deploy, roll back or drill it.

### Turn the CI on again

1. Fix the cause in the service repo.
2. Make the Infisical identities again, as in [add-an-app.md](add-an-app.md), steps 10 and 11. Put their new IDs in the variables `INFISICAL_IDENTITY_ID` and `INFISICAL_DRILL_IDENTITY_ID` of the service repo.
3. Set `"ci_enabled": true` and merge. OpenTofu makes a new Tailscale identity.
4. Copy the new `ts_client_ids` and `ts_audiences` values from the apply log into the variables `TS_CLIENT_ID` and `TS_AUDIENCE` of the service repo.
5. Turn GitHub Actions on again. Run the deploy workflow, then the restore drill.

## Retire an app for good

The backups outlive the app. OpenTofu forgets the bucket, its lock and its lifecycle rule. All three stay in Cloudflare. The rule still deletes each dump after 42 days by default, so copy the last dump if you need it for longer.

1. Take a last dump. Not run live.

   ```sh
   ssh deploy@<server> docker exec -e BACKUP_JITTER_SECONDS=0 <app>-backup /backup.sh
   ```

2. If you need the data for longer than the lifecycle rule allows, copy the dump and its receipt to a place of your own. Find `<stamp>` with step 3 of [restore.md](restore.md). Keep the app's age key with the copy. Without the key, nobody can read the dump. Not run live.

   ```sh
   ssh deploy@<server> "docker exec <app>-backup sh -c 'rclone cat \"r2:\$R2_BUCKET/<app>/<stamp>.dump.age\"'" >"<stamp>.dump.age"
   ssh deploy@<server> "docker exec <app>-backup sh -c 'rclone cat \"r2:\$R2_BUCKET/<app>/<stamp>.receipt.txt\"'" >"<stamp>.receipt.txt"
   ```

3. In the service repo, turn GitHub Actions off, so that no deploy starts the app again. Pause the app's checks in Healthchecks.io and UptimeRobot. Not run live.

4. From the app repo, on a machine on the tailnet, stop the app and its backup accessory. Not run live.

   ```sh
   kamal app stop
   kamal accessory stop backup
   ```

5. In the infra repo, open a pull request that removes the app from `apps.auto.tfvars.json`. Read the plan. For this app it must do only this:
   - forget the bucket, its lock and its lifecycle rule
   - delete the DNS record
   - delete the Tailscale identity, if the app still has one
   - update the tailnet policy

   If the plan deletes a bucket, a lock or a lifecycle rule, the plan guard refuses it. It also refuses a plan that forgets a lock and makes a weaker one on the same bucket under another resource name.

6. Merge it. The normal apply does it, with no input. Not run live.

7. In Cloudflare, delete the app's R2 token. In Infisical, delete the identities `<app>-deploy` and `<app>-drill`. In Tailscale, revoke auth keys and remove devices with the tag `tag:ci-<app>`. Not run live.

8. Keep the Infisical project `<app>-drill` as long as you keep a dump. It holds the age key.

The app's database and roles stay on `platform-db`, and its containers and images stay on the server. Slipway has no script that removes them. Dropping the database is a data delete, so ask the owner first.

The bucket stays too, even when it is empty. Delete it by hand in Cloudflare if you want it gone.

## Bring an app back under the same name

The bucket still exists, so OpenTofu cannot create it. Import it first. The Cloudflare provider cannot import the [lock](https://github.com/cloudflare/terraform-provider-cloudflare/blob/v5.30.0/docs/resources/r2_bucket_lock.md) or the [lifecycle rule](https://github.com/cloudflare/terraform-provider-cloudflare/blob/v5.30.0/docs/resources/r2_bucket_lifecycle.md). OpenTofu plans to create both, and the provider then writes the rules of the module over the ones on the bucket.

1. In the infra repo, add the app to `apps.auto.tfvars.json` again. In the same pull request, add this block to `main.tf`:

   ```hcl
   import {
     to = module.backups["<app>"].cloudflare_r2_bucket.this
     id = "<backup-account-id>/<prefix>-<app>/default"
   }
   ```

2. Read the plan. It must import the bucket and create its lock and its lifecycle rule. If it wants to create or replace the bucket, stop. Compare the new lock with the one on the bucket in Cloudflare. The plan guard cannot do that, because the plan does not show a lock that OpenTofu forgot earlier. If the lock on the bucket is longer, raise `lock_days` first.
3. Merge it. The normal apply does it, with no input. Not run live.
4. Remove the `import` block in the next pull request.
5. Make a new R2 token with Object Read & Write on the bucket `<prefix>-<app>` only. Put both `RCLONE_CONFIG_R2_*` values in the Infisical project `<app>`. Make the two Infisical identities again, as in [add-an-app.md](add-an-app.md) steps 10 and 11. Not run live.
6. In the service repo, turn GitHub Actions on again. The retirement turned it off, and nothing else turns it on. Not run live.

   ```sh
   gh api -X PUT repos/<owner>/<service-repo>/actions/permissions -F enabled=true
   ```

   Then compare the allowed actions in the repo settings with those of another service repo.

7. From the app repo, on a machine on the tailnet, reboot the backup accessory. It reads the new token only on reboot. `kamal accessory boot` skips a container that exists, so it does not help here. Kamal logs in to GHCR on the server first, so `gh` needs the `read:packages` scope, as in [add-an-app.md](add-an-app.md) step 17. If the server was replaced since the retirement, the app's database is gone. Then do [add-an-app.md](add-an-app.md) step 16 before this step, and restore the last dump after it, as in [restore.md](restore.md#if-the-whole-server-is-gone). Not run live.

   ```sh
   export KAMAL_REGISTRY_PASSWORD="$(gh auth token)"
   infisical run --env=prod --projectId=<id of project <app>> -- kamal accessory reboot backup
   kamal registry logout
   ```

8. Run one backup by hand, then list the newest dump. Its time must be the time of this run. Not run live.

   ```sh
   ssh deploy@<server> docker exec -e BACKUP_JITTER_SECONDS=0 <app>-backup /backup.sh
   ssh deploy@<server> "docker exec <app>-backup sh -c 'rclone lsf --use-server-modtime --format tp --include \"*.dump.age\" \"r2:\$R2_BUCKET/<app>/\"'" | sort | tail -n 5
   ```

   If no dump was left to restore, the database has no migrations table yet, and the backup fails. Then do this step after the first deploy, [add-an-app.md](add-an-app.md) steps 18 and 19.

   The backup check in Healthchecks.io must show a ping from this run. If the run failed or the ping is missing, stop. The app has no working backup.

9. Resume the app's checks in Healthchecks.io and UptimeRobot. The retirement paused them. UptimeRobot reports the app as down until the first deploy is live. Only now is the backup monitoring restored. Not run live.
10. Go on with [add-an-app.md](add-an-app.md), from step 13, the GitHub variables. Skip steps 16 and 17. The retirement kept the app's database, and step 7 above did the backup accessory. Finish steps 6 and 9 above before the first deploy, steps 18 and 19.
