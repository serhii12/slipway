---
name: release-check
description: Prove which commit is live for an app. Use after a deploy, after a rollback, or when someone asks what is running. Read-only.
allowed-tools: Bash(git rev-parse:*) Bash(git log:*) Bash(gh run list:*) Bash(gh run view:*) Read
---

# Release check

Use `curl` for GET requests only. Never pass `-X`, `-d`, `--data`, `-F`, `-T` or `--upload-file`. `curl` is not pre-approved, so the owner approves each call.

Report in three parts: what the config declares, what you observed now, and what is still unknown.

1. Read the expected SHA: the input SHA, or `git rev-parse origin/main`.
2. Read `proxy.host` from `config/deploy.yml`.
3. Run `curl -fsS https://<host>/version.json`. Record the `sha` value.
4. Run `curl -fsS -o /dev/null -w '%{http_code}' https://<host>/up`. Record the code.
5. Read the last deploy run with `gh run list --workflow deploy.yml --limit 1`.

Count a release as live only when `/version.json` returns the expected SHA and `/up` returns 200.

End with one line: `LIVE <sha>` or `NOT LIVE: <reason>`.

Do not deploy, roll back, restart or change config. If a change looks needed, stop and ask the owner.
