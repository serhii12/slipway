---
name: preflight
description: Check that a service repo is ready for its first Slipway deploy. Use before the first deploy of a new app. Read-only.
allowed-tools: Read Grep Glob Bash(git ls-remote:*) Bash(gh variable list:*)
---

# Preflight

Use `curl` for GET requests only. Never pass `-X`, `-d`, `--data`, `-F`, `-T` or `--upload-file`. `curl` is not pre-approved, so the owner approves each call.

Report each item as pass, fail or unknown, with the file and line or the command output.

1. `.github/workflows/deploy.yml` calls `<owner>/slipway/.github/workflows/deploy.yml@<40-hex SHA>`. No `<full-sha>` placeholder is left.
2. The job grants `contents: read`, `packages: write`, `id-token: write` and `attestations: write`. A private repo that is not on GitHub Enterprise Cloud passes `attest: false`.
3. The `app` input is the same in `deploy.yml`, `rollback.yml` and `restore-drill.yml`, and equals `service` in `config/deploy.yml`. `image` there is `<owner>/<app>` in lowercase and `registry.server` is `ghcr.io`. All three are plain text. The deploy checks its own `app` only, so compare the other two callers by hand.
4. The deploy and the rollback set `app_dir` and `app_url` to the same values. The drill has neither. It sets `host` to the server of the backup accessory. `config/deploy.yml` has a unique `service`, its own `proxy.host`, `proxy.healthcheck.path: /up` and `deploy_timeout: 120`. `ssh` has `user: deploy` and no `key_data`.
5. The backup accessory image is `ghcr.io/<owner>/slipway-backup:<40-hex SHA>`. No `<sha>` placeholder is left. `R2_BUCKET` names this app's own bucket. `MIGRATIONS_TABLE` and `MIGRATIONS_COLUMN` match the app's migration tool. Its `DATABASE_URL` comes from `BACKUP_DATABASE_URL`. No `db` accessory is left: the database is on the server's shared Postgres.
6. `.kamal/hooks/pre-deploy` is executable, and its `migrate_command` has no `<...>` placeholder.
7. `.kamal/secrets` holds only `NAME=$NAME` lines and no `SSH_PRIVATE_KEY`.
8. The repo variables `TS_CLIENT_ID`, `TS_AUDIENCE`, `INFISICAL_IDENTITY_ID`, `INFISICAL_PROJECT`, `INFISICAL_DRILL_IDENTITY_ID` and `INFISICAL_DRILL_PROJECT` exist. With a self-hosted Infisical, `INFISICAL_API_URL` exists too. Evidence: `gh variable list`.
9. The repo has no Actions secrets for deploys. Evidence: the owner's word or the settings page. Otherwise report unknown.
10. The Dockerfile accepts `ARG GIT_SHA` and the app serves `GET /up` and `GET /version.json`.
11. `curl -fsS https://<host>/up` fails or answers. Record which. A new app has no answer yet, so its first deploy is a manual run with `first_deploy` set to `true` and `sha` set to a commit that passed `ci`. `deploy.yml` still has `first_deploy: ${{ inputs.first_deploy || false }}`.
12. `rollback.yml` sets `migrations_dir` to a folder that exists, relative to `app_dir`, and sets `host`.
13. The repo has a workflow with the name `ci` that runs on each push to the default branch. The deploy waits for it.
14. No accessory in `config/deploy.yml` opens a port outside loopback. Each `port`, and each `publish` under `options`, starts with `127.0.0.1:` or `[::1]:` and holds one address and port mapping only. No `publish-all` is there. `network`, and `network` or `net` under `options`, is not `host` and is a plain Docker network name. Each name under `options` holds only `a-z`, `0-9` and `-`. No value there starts with a dash, except a negative number, or with `${`. An accessory without a port is the normal case, because other containers reach it on the `kamal` network. The deploy checks this too, but it does not boot accessories, so check it before the first `kamal accessory boot`. The deploy does not check the `options` of a server role, and the rollback checks nothing here. So read those `options` for `publish`, `publish-all`, `network` and `net` by hand. Ports 80 and 443 belong to kamal-proxy, which is not an accessory. If ERB writes a port, a network or an option, report unknown.

Separate what the files declare from what you observed and from what is unknown.

Do not create variables, secrets, servers or DNS records. If an item fails, stop and tell the owner what to set.
