---
name: restore-drill
description: Check the evidence that the last backup restores. Use monthly, or when someone asks whether backups work. Read-only. Stops before any change.
allowed-tools: Bash(gh run list:*) Bash(gh run view:*) Bash(git log:*) Read
---

# Restore drill check

This skill reads evidence. It does not run the drill. It does not touch a server, R2, Infisical or a database.

For each item, report pass, fail or unknown, with the evidence.

1. The last `restore-drill` run in the service repo is less than 35 days old. Evidence: `gh run list --workflow restore-drill.yml --limit 1`.
2. That run succeeded. Evidence: `gh run view <id>`.
3. The log shows `Restoring <app>/<stamp> (uploaded <time>)`. The upload time is less than 26 hours older than the run.
4. The log shows no `pg_restore` error.
5. The log shows `Drill passed`. Any `Drill failed` line gives the reason. Report it as is.
6. The nightly backup check in Healthchecks.io is up. Evidence: a status that the owner shares. Otherwise report unknown.

End with one line: `BACKUP PROVEN <stamp>` or `BACKUP NOT PROVEN: <reason>`.

If an item fails, say what the owner must do. Do not do it.
