# Alerts

This guide lists every alert in a Slipway setup, who sends it, who gets it, how to test delivery and what Slipway does not cover.

Nothing in this kit has run on real accounts yet. No live alert has reached a human from a real Slipway server.

## Alerts Slipway wires or expects

| Signal | Who sends it | Who gets it | Notes |
|---|---|---|---|
| Nightly app database backup | `<app>-backup` (`images/backup/backup.sh`) sends outbound pings (`/start`, success or `/fail`) to Healthchecks.io (`HC_PING_URL`) | Owner via Healthchecks.io integration | A missed ping alerts if the backup never starts. Checks made through the API have no alert channel unless you set `channels`. |
| Monthly app restore drill | `restore-drill.yml` (`images/backup/drill.sh`) pings Healthchecks.io (`HC_DRILL_URL`) after receipt match. GitHub Actions reports job failures. | Owner via Healthchecks.io and GitHub notifications | A green Healthchecks.io check and a red GitHub job can both be true if cleanup fails after the ping. Check both. |
| Self-hosted Infisical backup and drill | `infisical-backup` pings `HC_PING_URL` nightly. A person pings `HC_DRILL_URL` after running the manual monthly drill. | Platform owner via Healthchecks.io | See [self-hosted-infisical.md](self-hosted-infisical.md#drill-the-infisical-backup). |
| Nightly infrastructure drift | `infra.yml` drift job pings Healthchecks.io (`HC_DRIFT_URL`, optional) with success or `/fail`. GitHub Actions reports job failures. | Platform owner via Healthchecks.io and GitHub notifications | Drift checks run on a schedule in the private infra repo. |
| Public app outage | UptimeRobot polls `https://<app host>/up` every 5 minutes | Owner via UptimeRobot alert contacts | Set up per app in [add-an-app.md](add-an-app.md) step 22. |
| Deploy, rollback and infra failures | GitHub Actions workflow runs | Repo watchers and configured GitHub notification channels | Watch the infra repo and every service repo. |
| Server metrics, container stats, app telemetry and server auth log | `platform-otel` (`templates/platform/otel/collector.yaml`) exports to your telemetry backend | Owner via alert rules in your telemetry backend | Slipway ships the collector only. You bring the backend and define its alert rules. |

## Alert rules to create in your telemetry backend

`platform-otel` ships host metrics, Docker container stats, container logs, app traces and metrics, and collector self-metrics to your telemetry backend. The collector also reads `/var/log/auth.log` from the server through the `/hostfs` mount (`file_log/auth`, `start_at: end`). It sends lines of login, sudo and account programs only. It removes the command, variables and folders of a sudo or pkexec call, a user name that sshd calls invalid and all text after it except the source address and port, and the user name of a failed console login. Then the lines go through the same redaction pipeline to your logs backend.

These limits apply to `/var/log/auth.log` (see the comments in `templates/platform/otel/collector.yaml`):

- A Tailscale SSH session shows up as a `login` or `su` line. Only a root shell also shows the tailnet IP.
- The file does not name the tailnet user or tag. `tailscaled` writes that line to the journal and `/var/log/syslog`, and the collector reads neither.
- A refused Tailscale SSH login leaves no line in `/var/log/auth.log`, because Tailscale refuses it before any session starts.
- User names and IP addresses of logins leave the server and go to your logs backend.
- sshd also logs text that a client program sends, such as a disconnect message or a version string. The collector does not remove that text. A client can write an address there, so such a line can hold an address that sshd did not write.
- It is unverified that the Hetzner Ubuntu image writes `/var/log/auth.log`. Without that file, the collector sends no login line and logs no error. Log in once and look for that login in your backend.
- Root on the server can stop the collector or edit `/var/log/auth.log`. Lines written while the collector is down are not sent on restart.

Create alert rules in your telemetry backend for these events:

1. **SSH and server logins:** alert on repeated authentication failures, unexpected user logins or root logins in the server auth log.
2. **Disk space:** alert when root filesystem usage crosses 80% (warning) and 90% (critical).
3. **Memory pressure:** alert when server memory stays high or a container approaches its memory cap.
4. **Container restarts:** `templates/platform/otel/collector.yaml` uses `docker_stats` defaults, where `container.restarts` and `container.uptime` are off. To alert on restarts of `platform-db`, `platform-otel`, `kamal-proxy` or an app container, enable `container.restarts` in `docker_stats` and validate the collector config first. Without that change, alert on repeated startup lines in the Docker logs that `file_log/containers` already ships.
5. **App error spikes:** alert on sustained HTTP 5xx responses or error trace bursts per `service.name`.
6. **Collector queue health:** alert when the collector's own Prometheus metrics show a full export queue or dropped items.

## By-hand provider steps

Slipway does not configure account security or login alerts at your cloud providers. Enable these by hand on every account before going live.

1. **GitHub:** turn on 2FA (passkey or hardware key). Turn on email alerts for account sign-ins, new SSH keys, new tokens, secret scanning and Dependabot alerts. Watch workflow failures on the infra repo and every service repo.
2. **Hetzner Cloud:** turn on 2FA on your account. Turn on email notifications for logins, billing and server incidents.
3. **Cloudflare (traffic and backup accounts):** turn on 2FA on both accounts. Enable login and billing emails. Add Cloudflare notifications for WAF or DDoS spikes, origin error spikes and Authenticated Origin Pulls certificate expiry. Cloudflare sends no expiry notice for Origin CA certificates, so track those dates in your non-secret expiry ledger ([secret-rotation.md](secret-rotation.md)).
4. **Tailscale:** turn on 2FA at your identity provider. Enable Tailscale notifications or webhooks for new nodes, new auth keys, policy changes and expiring node keys.
5. **Infisical:** turn on MFA (2FA) on every human admin account. Enable login alerts on Infisical Cloud. Self-hosted Infisical has no audit log without a paid license ([self-hosted-infisical.md](self-hosted-infisical.md)).
6. **Healthchecks.io and UptimeRobot:** turn on 2FA on both accounts. Attach at least one alert channel (such as email, Slack or PagerDuty) to every check.

## Test alert delivery

An alert channel that never fired is unproven. Test delivery after initial setup and after changing notification channels.

WARNING: Testing live alerts can page people or send test failures to production checks. Stop and ask the owner before running tests on live accounts.

1. **Healthchecks.io channel test:** open your Healthchecks.io integrations and send a test notification. Confirm a person receives it.
2. **Backup ping test:** run a manual backup on the server and confirm the backup check shows a fresh ping.

   ```sh
   ssh deploy@<server> docker exec -e BACKUP_JITTER_SECONDS=0 <app>-backup /backup.sh
   ```

3. **Failure ping test:** create a temporary throwaway check in Healthchecks.io with the same alert channel, send a `/fail` ping with `curl`, confirm the alert arrives and then delete the throwaway check.
4. **Restore drill test:** run the `restore-drill` workflow by hand in the service repo. Confirm the log prints `Drill passed` and the drill check in Healthchecks.io shows a ping from the same run.
5. **Drift test:** inspect the next scheduled nightly drift run in the infra repo. The infra caller template exposes only `plan` and `apply` for manual runs, so drift runs on its schedule. Confirm `HC_DRIFT_URL` updates when healthy and that GitHub sends a failure notice when a run fails.
6. **UptimeRobot test:** send a test alert from your UptimeRobot alert contact settings. Confirm a person receives it.
7. **Telemetry backend test:** confirm host metrics, container stats, app telemetry and server auth log entries appear in your backend. Trigger each alert rule with a test threshold and confirm a person receives the alert.

## What Slipway does not alert on

- Refused Tailscale SSH logins and tailnet user or tag names (none appear in `/var/log/auth.log`).
- Provider account logins, billing spikes, console changes or new API tokens at GitHub, Hetzner, Cloudflare, Tailscale or Infisical (unless you turn on the provider alerts above).
- Secret reads or edits inside a self-hosted Infisical without a paid license (no audit log).
- Origin CA certificate expiry (Cloudflare sends no expiry notice).
- Manual changes made on a server outside OpenTofu, such as extra containers or edited system files.
- Changes or loss of files in app Docker volumes outside Postgres.
- Outages of Healthchecks.io, UptimeRobot or your telemetry backend itself.
