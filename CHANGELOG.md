# Changelog

Slipway has no version tags yet. Service repos pin a commit SHA. Read this file before you move a pin.

## Unreleased

### Changes that need action

- Docs move: long `README.md` sections moved to separate files under `docs/`, so old `README.md#...` anchors are gone. Update any bookmark or link:
  - deploy flow moved to [docs/deploy-flow.md](docs/deploy-flow.md)
  - status, design limits, out-of-scope list and unverified list moved to [docs/status.md](docs/status.md)
  - trust boundaries and server topology moved to [docs/access.md](docs/access.md)
  - repo layout, workflow inputs, GitHub variables and OpenTofu variables moved to [docs/reference.md](docs/reference.md)
  - immutable OIDC subject commands moved to [docs/oidc-subjects.md](docs/oidc-subjects.md)
  - 26 platform setup steps moved to [docs/platform-setup.md](docs/platform-setup.md)
  - 22 service adoption steps moved to [docs/add-an-app.md](docs/add-an-app.md)
  - day-two tasks and infra and backup diagrams moved to [docs/operations.md](docs/operations.md)
- Breaking: the deploy checks named fields of each accessory in `config/deploy.yml` and stops when one of them can open a port outside loopback. It reads the key, `service`, `port`, `network`, `options`, `volumes`, `files`, `directories`, and the names under `labels` and `env.clear`. It refuses:
  - a port that is not on loopback, with `port` or with `publish` under `options`, an empty `publish`, and every `publish-all`. Remove the port if only other containers use it. They reach the accessory on the `kamal` network. Else write `127.0.0.1:<port>:<port>` or `[::1]:<port>:<port>`. Any address in `127.0.0.0/8` and any spelling of `::1` pass. An IPv4 address inside an IPv6 one does not. The protocol is `tcp`, `udp` or `sctp`, in any case. An empty `port` passes, because Kamal then publishes nothing.
  - the network `host`, with `network` or with `network` or `net` under `options`, and a network name with other characters than letters, digits, `_`, `.` and `-`.
  - an option name with other characters than `a-z`, `0-9` and `-`, such as `memory=128m -P`, and an option value that starts with a dash or with `${`. This can refuse a config that works, such as `hostname: ${HOSTNAME}`. Write the value out. A negative number such as `-1` passes.
  - an accessory key or a `service` with other characters than letters, digits, `_`, `.` and `-`. A `service` starts with a letter or a digit.
  - a space, a quote or a shell character in a volume, in the server side of a file, in a directory, or in the name of a label or a clear variable. Kamal does not quote these. `$HOME`, `$PWD`, `$USER` and `$(pwd)` pass. Any other variable, such as `${DATA_ROOT}/d:/d`, does not. Write the full path. A quote or a backslash does not make a path with a space pass. Use a path without a space, or a symlink without a space on the server.

  The error names the accessory and the field, never the value. Then run `kamal accessory reboot <name>`, because a running container keeps its old port.

  The check is no proof that no port is open. It does not read `image`, `registry`, `cmd`, `host`, `hosts`, `role`, `roles`, `tag`, `tags` or `proxy` of an accessory, the local side, `mode` and `owner` of a file, the values of labels and variables, or the top-level `logging`. A space in `image` or in the name of a `logging` option can still carry a Docker flag. So can `cmd` after an option that lacks its value. The check does not read the options of a server role, and the rollback workflow does not check at all. Ports 80 and 443 of kamal-proxy stay as they are.
- The service template runs the app with `cap-drop: ALL` and `security-opt: no-new-privileges:true`. New apps get both. For an existing app, copy the two lines to `servers.web.options` and deploy. The pre-deploy hook runs the migration with the same limits already. If the entrypoint of your image runs `chown` or changes the user as root, set `USER` in the Dockerfile first. The template also holds `read-only` and `tmpfs: /tmp` as comments. Turn both on together if your app writes to `/tmp` only.
- App names must not end in `-app`, `-owner` or `-backup`. `scripts/app-database.sh` and the deploy, rollback and drill workflows refuse such a name. The group role of such an app has the name of a login role of another app.
- `scripts/app-database.sh` sets a `statement_timeout` of 60 seconds and an `idle_in_transaction_session_timeout` of 5 minutes on `<db>_app`. They apply at the next run of the script, to new connections. Change them with `--statement-timeout` and `--idle-in-transaction-timeout`. Pass the same flags on every run, in a password rotation too. A run without them sets the defaults again. `0` turns one off.
- The nightly backup of each app starts up to 30 minutes after 03:00 UTC. The delay comes from the app name. Run a backup by hand with `docker exec -e BACKUP_JITTER_SECONDS=0 <app>-backup /backup.sh`.
- `scripts/pin-slipway.sh` refuses a full SHA that is not a commit on the default branch of the Slipway repo. `--allow-unmerged` skips the check.
- Owners of an infra repo: follow [Move an infra repo to this version](#move-an-infra-repo-to-this-version) before you merge the new pin.
- Servers are locked now. A replacement needs an unlock first, and a delete, a resize or an unlock needs a manual infra run that names the server. A normal apply refuses all four. The named run works on the default branch only. See [docs/host-replacement.md](docs/host-replacement.md).
- The infra plan guard refuses these changes, and no input allows them: a change of `public_net`, `iso` or `rescue` on an existing server, a server outside the server module, a protected step on a server that a `moved` block moves or an `import` block imports in the same plan, a server that gets another name than its address, a new server with `user_data` that does not wait for the new key, two lock or two lifecycle resources on one bucket even when the plan changes neither, and any change to a leftover (`deposed`) server, volume or bucket.
- On a pull request, the plan guard refuses a replacement that no named run can apply, for example one where the new server gets another name. It used to advise a run that would fail. A rename of an existing server is refused too.
- A named infra run prints what it does, with the Hetzner server ID, in the log and in the job summary. Read it before you retry a failed `replace_server`, because a second run can delete the new server. A tainted, locked server and the server of a self-hosted Infisical have their own steps in [docs/host-replacement.md](docs/host-replacement.md).
- A manual apply on another branch than the default one fails now. The old infra workflow template skipped it, which looked like success. Copy the template again.
- New servers reboot for updates at 04:30, not 04:00, so the backups can finish. Existing servers keep 04:00 until you change it by hand, as below.
- The infra workflow runs `tofu init -lockfile=readonly`. It fails when `.terraform.lock.hcl` is missing from the infra repo or names another provider version.
- The infra code needs OpenTofu 1.12 or newer. The workflow default is new enough. Check your `tofu_version` input, if you set one, and your laptop.
- OpenTofu refuses inputs that it took before: two apps with one name, two apps with one repo ID even when the CI of one is cut off, a cut-off app with a malformed `repo`, an app on the self-hosted Infisical server, an app named `infra` or `infra-plan` with the default tags, a tag without `tag:`, two equal tags, an operator key that is not one line of an OpenSSH public key, a server image other than Ubuntu 24.04, and `github_repositories` without `github_owner`.
- Servers no longer reach a self-hosted Infisical. If something on a server reads from it, move that read to CI.
- Removing an app from `apps` no longer fails. It deletes the app's DNS record and its Tailscale identity, and it forgets the backup bucket. To cut off only the CI, set `"ci_enabled": false`. See [docs/retire-an-app.md](docs/retire-an-app.md).
- `scripts/pin-slipway.sh` and `scripts/check-pins.sh` need bash 4 or newer, and say so. On macOS, run `brew install bash`.
- The pre-deploy hook template caps the migration container at 512 MB and gives it a writable `/tmp`. Copy the new hook to get both. Raise `migrate_memory` if a migration exits with 137. The `/tmp` is `noexec`.
- Breaking: the `app` input of the deploy workflow must equal `service` in `config/deploy.yml`. `service` must be plain text, not ERB. The deploy stops otherwise.
- Breaking: the secrets file of the platform template is `.kamal/secrets-common` now. With `-d <server>`, Kamal does not read `.kamal/secrets`. In the infra repo, run `git mv platform/.kamal/secrets platform/.kamal/secrets-common`.
- Breaking: `image` in `config/deploy.yml` must be `<owner>/<app>` in lowercase, and `registry.server` must be `ghcr.io`. Kamal could deploy another image than the one that the workflow tested. `service`, `image` and `registry.server` must be plain text, each there once. Before the deploy, the workflow also compares them with the output of `kamal config`.
- Copy `templates/service/.kamal/hooks/pre-deploy` again. It takes the image of the migration from `kamal config`. Keep your `migrate_command`.
- Breaking: with `attest: false`, every deploy run builds the image again. A re-run puts a new digest under the same tag.
- With `attest: true`, a deploy reuses the image of its commit when the provenance verifies. If the image exists and does not verify, the deploy stops. Deploy a newer commit, or have the owner delete that image version in GHCR. If the image verifies but its labels name another commit or service, someone moved the tag. The deploy stops until you delete that tag.
- The smoke test, the read of the live version and the live checks of the deploy and the rollback need a 200 on `/version.json` and `/up`. They accepted a redirect before.
- Copy `templates/service/.github/workflows/deploy.yml` again to get manual runs with `sha` and `first_deploy`. [docs/host-replacement.md](docs/host-replacement.md) needs them. Keep your own values. For a first deploy, start a manual run with `first_deploy`. Do not edit the `first_deploy` line of the file.
- The scratch Postgres of the drill has a cap of 512 MB and 1 CPU. Raise `scratch_memory` or `scratch_cpus` if a drill of a large database fails or is slow.
- A drill waits up to 20 minutes for another drill on the same server, then it fails. Give each app its own hour in `restore-drill.yml`. The lock is a container with the name `slipway-drill-claim` on the server. Move every app on a server to this version, because a drill of an older pin takes no claim.
- The rollback guard refuses more migrations: `SET NOT NULL`, a new `NOT NULL` column, a new constraint, a unique index, a `CHECK`, `REFERENCES`, `UNIQUE`, `PRIMARY KEY`, `EXCLUDE` or `GENERATED` on a new column, and the same helpers of Rails and Alembic. It allows them on a table that the same migration creates. It needs bash 4 or newer, and perl.
- Existing setups: narrow the claim `job_workflow_ref` of each Infisical identity `<app>-deploy` to `deploy.yml` and `rollback.yml`, as in [docs/add-an-app.md](docs/add-an-app.md), step 10. The docs allowed every Slipway workflow before.
- Existing setups: add the claim `job_workflow_ref` to the two Tailscale identities `infra-apply` and `infra-plan`, as in [docs/platform-setup.md](docs/platform-setup.md), steps 16 and 17. The docs left it out before.
- An app must not migrate at start on the server, because `<db>_app` has no DDL rights. See [docs/add-an-app.md](docs/add-an-app.md).
- Apps that use node-postgres need `?uselibpqcompat=true&sslmode=require` in `DATABASE_URL` and `MIGRATE_DATABASE_URL`.

### Move an infra repo to this version

Do all of this in one pull request. `scripts/pin-slipway.sh` moves the pins, but it does not update the files that you copied. With the new modules and an old `main.tf`, your servers get locked and you have no setting to unlock them.

1. Finish or revert every open infra change first. The last apply on `main` must be green.
2. Copy `main.tf`, `variables.tf` and `outputs.tf` from `infra/envs/prod/` again. Keep your own edits. Set each module `source` to the git form, as in [docs/platform-setup.md](docs/platform-setup.md), step 19.
3. Copy `templates/infra-repo/.github/workflows/infra.yml` again. It has the four server inputs, and it also runs when only the workflow file changes.
4. Run `scripts/pin-slipway.sh --write <tag or SHA> <infra repo>`.
5. Commit `.terraform.lock.hcl` next to `main.tf`. If you have none, copy it from `infra/envs/prod/`. If your provider versions differ, run `tofu init -backend=false`, then `tofu providers lock -platform=linux_amd64`, in that folder.
6. Open the pull request and read the plan. For a setup that has no other open change, expect only this:
   - each server is updated in place: `delete_protection` and `rebuild_protection` turn on
   - the output `backup_buckets` gets its values
   - with a self-hosted Infisical, the tailnet policy loses the server access

   `destroy = false` alone plans no change. If the plan replaces or deletes a server or a bucket, stop.
7. Merge it. The normal apply does it, with no input.
8. Optional: add `HC_DRIFT_URL` to the Infisical project `slipway-infra-plan`.

Existing servers keep their old cloud-init. To give one the new log driver, Tailscale updates and the new reboot time, replace it, or do this by hand:

1. Run `ssh root@<server> tailscale set --auto-update`.
2. Put this in `/etc/docker/daemon.json` on the server:

   ```json
   {"log-driver": "json-file", "log-opts": {"max-size": "10m", "max-file": "3"}}
   ```

3. In a quiet hour, run `ssh root@<server> systemctl restart docker`. It stops every container on the server for a moment.
4. A container keeps the log driver that it was made with. Reboot each accessory with `kamal accessory reboot`, and deploy each app again. A reboot of `platform-db` stops the database of every app on the server.
5. In `/etc/apt/apt.conf.d/52slipway-reboot`, set `Unattended-Upgrade::Automatic-Reboot-Time` to `"04:30"`.

### Fixed

- The nightly drift job could send a green ping and then fail on a stale Cloudflare IP list. The list check runs first now, before the job loads secrets, and a failed check sends the failure ping. The job still looks for drift after it.
- The Cloudflare IP check of the nightly drift job could pass after a download that sent data and then failed. It checks each download now, and it refuses an empty list and a list with a line that is not an IP range. `scripts/refresh-cloudflare-ips.sh` refuses the same and leaves the file as it is, so copy it again. `tests/cloudflare-ips.sh` tests both.
- cloud-init did not reload sshd on a new Ubuntu 24.04 server, because `/run/sshd` did not exist yet and sshd had not started. It makes the folder first now.
- The infra output `backup_buckets` was always empty. It names each app's bucket now.
- New servers wrote container logs with Docker's `local` driver, so the shared collector found no log files. They use `json-file` with size limits now.
- A new operator SSH key would have replaced every server. OpenTofu ignores it on existing servers now. See [docs/secret-rotation.md](docs/secret-rotation.md#the-operator-ssh-key).
- `required_checks` in `github_repositories` may be empty.
- The infra template did not run when only its workflow file changed, so a new Slipway pin had no plan.
- `scripts/app-database.sh` did not check that the three URLs name one server. It checks now. A URL without a port counts as port 5432.
- `scripts/app-database.sh` could take the login away from a role of another app. It stops before any change when a role name exists with another purpose. If an interrupted run of the old script left a role that cannot log in, drop that role and run again.
- `scripts/app-database.sh` accepted a query parameter that replaces the host, port, user or database of a URL, such as `&host=`. It refuses those now. Other parameters, such as `connection_limit`, still pass.
- `scripts/pin-slipway.sh` read the wrong repo when `GIT_DIR` was set, as in a git hook.
- `scripts/app-database.sh` keeps the passwords out of the here-document, which bash can write to a temp file.
- The rollback workflow accepted a redirect on `/up`. It needs a 200 now. Its live check stops after five minutes even when every request hangs, and a transfer that fails after the headers no longer counts.
- The backup image workflow took the image digest from a read of the tag after the push. The digest is the one of the local image now, and the registry must agree.
- `tests/pin-slipway.sh` and `tests/backup-restore.sh` run on macOS.
- Kamal refused every image of the deploy workflow, because the image had no `service` label. The build sets it now.
- The deploy workflow took the image digest from a read of the tag after the push. The digest is the one of the local image now, and the registry must agree.
- The live check of the deploy stops after five minutes even when every request hangs. A transfer that fails after the headers no longer counts.
- The drill and [docs/restore.md](docs/restore.md) restore with `--exit-on-error`, not `--single-transaction`. A schema with thousands of tables ran out of locks.
- [docs/restore.md](docs/restore.md) keeps the maintenance page up during the swap.
- [docs/restore.md](docs/restore.md) reads the live SHA from the containers on the server. The newest successful run can name an older commit than the live one. The procedure also holds new deploys while it runs.
- A cancel of the drill before its first contact with the server failed on the host key. It has nothing to remove then, and passes now.
- `kamal registry logout` for the platform service has `-d <server>` in the docs.
- The rollback guard skipped a migration with a special character in its path, and one with the same text as another. It checks both now, and it refuses when git fails.
- A string, a quoted name or a comment could hide a new rule from the rollback guard, and `SET NOT NULL` on a new table was refused. The guard reads them as Postgres does now. The rows of `COPY FROM stdin`, an escape string over two lines and a change of the search path no longer hide a rule. It allows `CREATE TABLE ... AS`, a new partition of a new table, SQL text that a query only returns, and a column with the name `generated`. It allows a foreign key from a new table to an existing one. [docs/design.md](docs/design.md#schema-changes-ship-in-two-releases) states what that can break.
- The backup image build retries a failed download.
- Two drills that started together could both start a scratch Postgres, and a drill could remove the running one of another environment.
- A drill passed when its cleanup failed, and a cancelled drill left its network. A failed cleanup turns a passed drill red now.
- A retry could deploy an image without an SBOM when the first run stopped between the two attestations. The retry adds the SBOM now, and every deploy with `attest: true` needs a verified one.
- [docs/restore.md](docs/restore.md) ends with a deploy, not with `kamal app boot`. A dump can be older than a migration that the app needs, and only a deploy applies it. It also has steps for a database that is missing, and for an app that is already down.
- The docs and the service template say that a service repo needs its own `ci` workflow. The first deploy takes the SHA that passed it.
- The smoke test went on when it could not remove its container.
- The log masks the registry token of the image lookup.
- [docs/restore.md](docs/restore.md) runs Kamal from the app repo again after `scripts/app-database.sh`, and has its own retry steps for a server that is gone.
- [docs/design.md](docs/design.md#how-many-apps-fit-on-one-server) counts the monthly drill for each server size. With room for it, 1 app fits on a CPX22, 5 on a CPX32 and 14 on a CPX42.
- The docs say that kamal-proxy accepts any 2xx on `/up`. The checks of Slipway still need a 200.
- The docs list `INFISICAL_API_URL` as a seventh GitHub variable for a self-hosted Infisical, and say that the slug of an Infisical project does not have to equal the app name.
- The docs name the limit of 20 free checks at Healthchecks.io, and say that a check made through its API alerts nobody by default.
- The docs say that all apps on a zone share one origin TLS key, and name the option of one certificate per app host.
- [docs/design.md](docs/design.md#how-many-apps-fit-on-one-server) counts the memory of a deploy. With the full number of apps, a deploy fits under the caps on a CPX22 only.
- [docs/design.md](docs/design.md#what-a-passing-drill-proves) says what a passing drill proves, and why a green check and a red job can both be true.
- The docs say that a private infra repo needs GitHub Pro, Team or Enterprise for the environment `infra-apply`.
- [docs/self-hosted-infisical.md](docs/self-hosted-infisical.md) describes the pinned Infisical version, and says that its memory limits are below Infisical's guide.
- The docs are exact about what `scripts/check-pins.sh` compares, which credentials exist before Kamal installs, and which secrets the job blanks.

### Added

- New guides: [docs/security.md](docs/security.md) (16-item hardening checklist), [docs/alerts.md](docs/alerts.md) (alerts, telemetry rules, provider 2FA and delivery tests) and [docs/app-contract.md](docs/app-contract.md) (non-root containers, per-route rate limits, Turnstile and private admin routes).
- Community files and README assets: [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md) (Contributor Covenant 3.0), GitHub YAML issue forms under `.github/ISSUE_TEMPLATE/` (`1-bug.yml`, `2-idea.yml`, `3-question.yml` and updated `config.yml`), updated `.github/pull_request_template.md`, [CONTRIBUTING.md](CONTRIBUTING.md), [SECURITY.md](SECURITY.md) and light and dark README banner SVGs under `.github/assets/`.
- `tests/docs-links.sh` checks relative Markdown links and heading anchors in CI. It reads `href`, `src` and `srcset` of HTML tags too, and it refuses an empty target such as `[text]()`.
- The shared collector reads `/var/log/auth.log` of the server and sends its login lines to the logs backend. It sends lines of login, `sudo` and account programs only. It removes the command, the variables and the folders of a `sudo` or `pkexec` line, a user name that sshd calls invalid and all text after it except the source address and port, and the user name of a failed console login, because a person can type a secret there. A line about a changed user name with an invalid first user loses its address too. Then the lines go through the same redaction as the other logs. To get it, copy `templates/platform/otel/collector.yaml` again and run `kamal accessory reboot otel -d <server>`. User names and IP addresses of logins then leave the server. The file does not name the tailnet user of a Tailscale SSH login. The comment in the template lists the limits. It is unverified that the Ubuntu image of Hetzner writes this file. Without it, the collector sends no login and logs no error, so log in once and look for that login in the backend.
- `scripts/new-app.sh` does the file work for a new app: it copies the service templates, fills them in, pins them and prints the entry for `apps.auto.tfvars.json`. It is a dry run until you pass `--write`. See [docs/add-an-app.md](docs/add-an-app.md). It never prints the text of a file that exists in the target. `tests/new-app.sh` tests it.
- `scripts/plan-guard.sh` checks every infra plan before the apply. `tests/plan-guard.sh` tests it. On a pull request, it only warns about a change that one named manual run can apply. It refuses to replace or delete a server that is still locked, a named run without exactly one matching change, a new server without a new tailnet key, and a weaker lock on the same bucket under any resource name.
- The infra workflow takes `unlock_server`, `resize_server` and `destroy_server` next to `replace_server`.
- The infra workflow writes `ts_client_ids`, `ts_audiences` and `backup_buckets` to the job summary after each successful apply, as a table and as JSON. It shows no other output. A caller changes nothing. `tests/output-summary.sh` tests it.
- The infra workflow removes the provider credentials from the job env after the OpenTofu steps.
- `HC_DRIFT_URL`, an optional ping of the nightly drift job.
- `delete_protection` per server and `ci_enabled` per app.
- `infra_ci` and `infra_plan_ci` in `tailscale_tags`, for a self-hosted Infisical.
- [docs/retire-an-app.md](docs/retire-an-app.md) cuts off an app's CI, or retires the app and keeps its backups.
- The deploy input `sha` deploys one chosen commit of the default branch.
- The drill inputs `scratch_memory` and `scratch_cpus`.
- `tests/deploy-image.sh` runs the image steps of the deploy workflow against a local registry. CI runs it.
- `tests/restore-drill.sh` runs two drills at the same moment against the local Docker. CI runs it.
- `tests/e2e/` runs the whole kit once on a local OrbStack machine. CI does not run it.
- CI runs zizmor on the workflows.
- `tests/app-database.sh` tests the name, URL and flag checks of `scripts/app-database.sh` without Docker.
- The service template explains when `max(MIGRATIONS_COLUMN)` gives a wrong answer.
- [docs/status.md](docs/status.md) shows what works today, what is not possible and what is out of scope, with four diagrams across the docs.
