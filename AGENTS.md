# AGENTS.md

Slipway is a shared deploy kit. Service repos call its reusable workflows by full commit SHA. A change here reaches every app at its next pin.

## Report evidence in three parts

- Declared: what the code and config say, with file and line.
- Observed: what a command showed now, with the time in UTC.
- Unknown: what you could not check.

## Stop and ask

Stop and ask the owner before a deploy, a rollback, a restore, a reboot, a payment, a data delete or a change to a live account. The skills in `skills/` are read-only.

## Secrets

- Never run `infisical`, `env` or `printenv`.
- Never read `.tfvars`, `backend.hcl`, OpenTofu state files or any secret value.
- Never ask the owner to paste a secret value in chat.
- Never print or echo a secret value in logs, diffs or reports.

## Rules for changes

- Pin every third-party action to a full commit SHA with a version comment. Resolve the SHA with `git ls-remote`.
- Pin every image by digest. Keep the backup image on the same Postgres major as the app database.
- Move a pin only to a release that is at least 7 days old, the Dependabot cooldown. `scripts/check-pins.sh` must pass.
- Every trust rule names a repo by its immutable IDs, `OWNER@OWNER_ID/REPO@REPO_ID`. Never use a wildcard in the owner or repo part.
- Give each app and each infra role its own credentials. No credential may reach another app or the platform.
- One repo per app. Never add a trust rule that lets one repo act for two apps.
- An app gets a database and roles on the server's shared Postgres through `scripts/app-database.sh` only. No role of one app may log in to the database of another.
- Put no secret value in the repo. Example files use `<...>` placeholders.
- Hardcode no account. Owners, names, tags and IDs come from inputs, variables or example files.
- Comments say why, never what.
- Rename an OpenTofu resource with a `moved` block and a comment with the reason.
- Never delete a backup bucket, its lock or its lifecycle rule through OpenTofu. They carry `lifecycle { destroy = false }`, so removing an app from `apps` forgets them and leaves the dumps in place. `scripts/plan-guard.sh` refuses to forget any other type. To forget one, change the guard in the same pull request and say why.
- The infra workflow unlocks, resizes, replaces or deletes a server only in a manual run on the default branch that names it: `unlock_server`, `resize_server`, `replace_server` or `destroy_server`. One input per run. The plan must hold exactly one change of that kind for that name. A replacement or a delete needs a server that is already unlocked. Never widen what an input allows.
- `scripts/plan-guard.sh` is an allowlist. When it cannot prove from the plan that a change is safe, it refuses. It sees one plan only. It cannot see a change by hand, a laptop apply or the rules of a lock that an earlier plan forgot. Do not claim more in the docs.
- Docs use short sentences, active voice and numbered steps.

## Checks to run before a pull request

```sh
actionlint -ignore 'unexpected key "queue" for "concurrency" section' \
  .github/workflows/*.yml templates/*/.github/workflows/*.yml
zizmor --offline .github/workflows/
shellcheck scripts/*.sh tests/*.sh images/backup/*.sh infra/modules/*/tests/*.sh \
  tests/e2e/*.sh tests/e2e/gh templates/platform/postgres/*.sh templates/service/.kamal/hooks/pre-deploy
hadolint images/backup/Dockerfile
scripts/check-pins.sh
tofu fmt -check -recursive infra
for d in infra/envs/* infra/modules/*; do (cd "$d" && tofu init -backend=false >/dev/null && tofu validate && { [ ! -d tests ] || tofu test; }); done
infra/modules/r2-backups/tests/retire.sh
tests/plan-guard.sh
tests/output-summary.sh
tests/docs-links.sh
tests/cloudflare-ips.sh
tests/collector-auth-log.sh
tests/pin-slipway.sh
tests/new-app.sh
tests/rollback-guard.sh
tests/app-database.sh
tests/deploy-image.sh
tests/restore-drill.sh
docker build -t slipway-backup:test images/backup && BACKUP_IMAGE=slipway-backup:test tests/backup-restore.sh
gitleaks git --redact .
```

`tests/backup-restore.sh` needs Docker. It starts its own shared Postgres, scratch Postgres and network, and removes them at the end.

`tests/collector-auth-log.sh` needs Docker, yq 4 and jq. It starts the pinned collector image without a network and removes the container at the end.

`tests/deploy-image.sh` needs Docker, yq 4, jq, curl, ruby and python3. It starts its own registry and removes it at the end.

`tests/restore-drill.sh` needs Docker, yq 4, jq and openssl. It starts its own containers and removes them at the end. It takes the container name `slipway-drill-claim`, so run one at a time.
