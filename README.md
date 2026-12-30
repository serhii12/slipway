# Slipway

Slipway is a shared deploy kit for small web apps on one Hetzner server behind Cloudflare. Every service repo calls its reusable workflows. With `attest: true` (the default), a commit becomes a verified, backed-up app with no deploy panel and no long-lived secret in GitHub. With `attest: false`, it skips image signing and verification.

Each app lives in its own GitHub repo. Every caller repo trust rule names one repo by its immutable IDs, so a monorepo would put every app behind the same trust. Slipway does not support a monorepo of apps. The `job_workflow_ref` claim still names the Slipway repo by owner and name.

Each server runs one shared Postgres 18 and one OpenTelemetry collector for the apps on it. Each app has its own database, its own 3 roles, its own backup container, R2 bucket and age key. [docs/design.md](docs/design.md#one-postgres-per-server) tells what that isolates and what it does not.

The step-by-step deploy flow, diagram and limits moved to [docs/deploy-flow.md](docs/deploy-flow.md).

## What works today

The feature tables, design limits and out-of-scope list moved to [docs/status.md](docs/status.md).

## What is in this repo

The repository layout table moved to [docs/reference.md](docs/reference.md#what-is-in-this-repo).

## Who can do what

The trust boundaries table, server topology diagram and limits moved to [docs/access.md](docs/access.md).

## Values that you set

The workflow inputs, GitHub variables and OpenTofu variables moved to [docs/reference.md](docs/reference.md#values-that-you-set).

## Find the OIDC subject of a repo

The immutable OIDC subject commands and table moved to [docs/oidc-subjects.md](docs/oidc-subjects.md).

## Set up the platform once

The 26 one-time platform setup steps moved to [docs/platform-setup.md](docs/platform-setup.md).

## Adopt Slipway in a new service

The 22 service adoption steps moved to [docs/add-an-app.md](docs/add-an-app.md).

## Day-two operations

The day-two tasks, named infra run diagram and backup/restore diagram moved to [docs/operations.md](docs/operations.md).

## What is not verified yet

The list of items that still need a live run on real accounts moved to [docs/status.md](docs/status.md#what-is-not-verified-yet).

## Contributing and security

Read [CONTRIBUTING.md](CONTRIBUTING.md). [CHANGELOG.md](CHANGELOG.md) lists what each change means for a repo that moves its pin. Report a vulnerability as [SECURITY.md](SECURITY.md) describes.

## License

Apache License 2.0. See [LICENSE](LICENSE).
