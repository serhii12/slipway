---
name: diagnose
description: Find why a deploy, an app or a backup is failing on a Slipway server. Use when a deploy fails, /up is not 200, or a Healthchecks.io alert fires. Read-only.
allowed-tools: Read Grep Bash(gh run list:*) Bash(gh run view:*) Bash(kamal app details:*) Bash(kamal app logs:*) Bash(kamal accessory details:*) Bash(kamal accessory logs:*) Bash(kamal proxy details:*)
---

# Diagnose

Use `curl` for GET requests only. Never pass `-X`, `-d`, `--data`, `-F`, `-T` or `--upload-file`. `curl` is not pre-approved, so the owner approves each call.

Work from the outside in. Stop at the first layer that fails.

1. Public URL: `curl -sS -o /dev/null -w '%{http_code}' https://<host>/up` and `curl -sS https://<host>/version.json`.
2. Last deploy run: `gh run view <id> --log-failed`. Name the step that failed. If the job cannot join the tailnet, check `ci_enabled` of the app in the infra repo's `apps.auto.tfvars.json`. `false` cuts off its CI. After a change back to `true`, `TS_CLIENT_ID` and `TS_AUDIENCE` need new values.
3. Proxy: `kamal proxy details`.
4. App container: `kamal app details`, then `kamal app logs --lines 200`.
5. Database: the shared Postgres of the server is `platform-db`, in the infra repo's `platform/`. There run `kamal accessory details db -d <server>`, then `kamal accessory logs db -d <server> --lines 100`. A slow query of another app on the same server shows here too.
6. Backup: `kamal accessory details backup`. It shows `unhealthy` when no backup succeeded for 26 hours. Then `kamal accessory logs backup --lines 100`.

Report three lists: declared (config and code), observed (command output with the time in UTC), and unknown.

Name one most likely cause and the evidence for it.

Do not deploy, roll back, restart, reboot or change config. If a fix is needed, stop and propose it to the owner.
