# Contributing

Slipway has one maintainer. For now, only people that the maintainer adds as collaborators can open a pull request. GitHub refuses a pull request from anyone else.

| You | Do this |
| --- | --- |
| Found a bug | [Open an issue](https://github.com/serhii12/slipway/issues/new/choose) with the commit SHA, what happened, what you expected, and redacted output |
| Have an idea or a question | [Open an issue](https://github.com/serhii12/slipway/issues/new/choose). Describe the problem first |
| Found a security problem | Do not open a public issue. Follow [SECURITY.md](SECURITY.md) |
| Need a change now | Fork the repo and pin your caller repos with `scripts/pin-slipway.sh --repo <owner>/<repo>` |
| Are a collaborator sending a pull request | Open an issue first for any change to a workflow input, a module variable, or the backup format |

Follow the [code of conduct](CODE_OF_CONDUCT.md) in every issue and pull request.

The rest of this page is for collaborators, forks, and coding agents.

## Set up

CI installs these pinned tool versions (`.github/workflows/ci.yml`):

- `actionlint` `v1.7.12`
- `shellcheck` `v0.12.0`
- `hadolint` `v2.16.1`
- `gitleaks` `v8.30.1`
- `zizmor` `v1.33.1`
- OpenTofu `1.13.11` (minimum `1.12` for `infra/`)

Local script and container tests also need:

- `bash` 4 or newer (on macOS, run `brew install bash`)
- Docker (for `backup-restore.sh`, `deploy-image.sh`, `restore-drill.sh`, and collector validation)
- `yq` 4, `jq`, `curl`, `ruby`, `perl`, `python3`, and `openssl`
- OrbStack (only for the manual local end-to-end pass in `tests/e2e/run.sh`)

## Run the checks

Run every check that matches what you changed. [AGENTS.md](AGENTS.md) lists the full pre-PR check list.

| What changed | Run |
| --- | --- |
| Any file | `gitleaks git --redact .` |
| Docs, `README.md`, `llms.txt`, or Markdown links | `tests/docs-links.sh` and `scripts/check-pins.sh` |
| Workflows (`.github/workflows/` or `templates/*/.github/workflows/`) | `actionlint -ignore 'unexpected key "queue" for "concurrency" section' .github/workflows/*.yml templates/*/.github/workflows/*.yml`, `zizmor --offline .github/workflows/`, `scripts/check-pins.sh` |
| Shell scripts or hooks | `shellcheck scripts/*.sh tests/*.sh images/backup/*.sh infra/modules/*/tests/*.sh tests/e2e/*.sh tests/e2e/gh templates/platform/postgres/*.sh templates/service/.kamal/hooks/pre-deploy` |
| `images/backup/Dockerfile` or backup scripts | `hadolint images/backup/Dockerfile`, `scripts/check-pins.sh`, `docker build -t slipway-backup:test images/backup && BACKUP_IMAGE=slipway-backup:test tests/backup-restore.sh` |
| `infra/` modules or example env | `tofu fmt -check -recursive infra`, `tofu init -backend=false && tofu validate && tofu test` in each folder, and `infra/modules/r2-backups/tests/retire.sh` |
| `templates/platform/otel/collector.yaml` | The pinned `otelcol-contrib validate` Docker command in `.github/workflows/ci.yml`, and `tests/collector-auth-log.sh` |
| The Cloudflare IP check in `.github/workflows/infra.yml` or `scripts/refresh-cloudflare-ips.sh` | `tests/cloudflare-ips.sh` |
| `scripts/plan-guard.sh` or `scripts/output-summary.sh` | `tests/plan-guard.sh` and `tests/output-summary.sh` |
| `scripts/pin-slipway.sh` or `scripts/new-app.sh` | `tests/pin-slipway.sh` and `tests/new-app.sh` |
| `scripts/rollback-guard.sh` or `scripts/rollback-rules.pl` | `tests/rollback-guard.sh` |
| `scripts/app-database.sh` | `tests/app-database.sh` and `tests/backup-restore.sh` |
| Deploy image steps or restore drill locking | `tests/deploy-image.sh` and `tests/restore-drill.sh` (run one drill test at a time) |
| Workflows, templates, or `cloud-init.yaml` | Optional manual pass: `tests/e2e/run.sh` (needs OrbStack) |

## Rules for pull requests

1. Open an issue first for a change that alters a workflow input, a module variable, or the backup format.
2. Keep each pull request to one change.
3. Sign your commits. The default branch refuses unsigned commits.
4. Run the checks in [AGENTS.md](AGENTS.md) before you push.
5. Pin any new action by full commit SHA with a version comment. Pin any new image by digest. Move pins only to releases that are at least 7 days old.
6. Add a test only when it can find a real defect. Name it by the behavior it proves.
7. Write docs in short sentences, active voice, and numbered steps.
8. Add a line to [CHANGELOG.md](CHANGELOG.md) when a repo that moves its pin must act.

By contributing, you agree that your contribution is licensed under the Apache License 2.0. See [LICENSE](LICENSE).
