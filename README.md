<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/banner-dark.svg">
    <img src=".github/assets/banner-light.svg" alt="slipway" width="720">
  </picture>
</p>

<p align="center">
  A shared deploy kit for small web apps on Hetzner servers behind Cloudflare. Service repos call its reusable workflows pinned by commit SHA.
</p>

<p align="center">
  <a href="https://github.com/serhii12/slipway/actions/workflows/ci.yml"><img src="https://github.com/serhii12/slipway/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-blue" alt="License: Apache-2.0"></a>
  <a href="https://scorecard.dev/viewer/?uri=github.com/serhii12/slipway"><img src="https://api.scorecard.dev/projects/github.com/serhii12/slipway/badge" alt="OpenSSF Scorecard"></a>
</p>

Built and tested with local stand-ins and mock providers only. Nothing in this kit has run on real accounts yet. See [docs/status.md](docs/status.md) for what local tests cover and what still needs a live run.

Slipway brings reusable GitHub Actions workflows, OpenTofu modules, Kamal templates, a Postgres 18 backup image, guard scripts, and read-only agent skills. Each app lives in its own repo and deploys over Tailscale SSH with per-app secrets from Infisical through GitHub OIDC.

It is not a hosted PaaS, a web control panel, or a monorepo tool. Each app still owns its own tests, Dockerfile `USER`, migrations, and per-route limits ([docs/app-contract.md](docs/app-contract.md)).

**Contents:** [What you get](#what-you-get) · [How a commit ships](#how-a-commit-ships) · [Who can reach what](#who-can-reach-what) · [Know the limits](#know-the-limits) · [Quick start](#quick-start) · [Guides](#guides) · [Commands](#commands) · [Work with agents](#work-with-agents) · [Layout](#layout) · [Contributing, security, and license](#contributing-security-and-license)

## What you get

| Part | What is there |
| --- | --- |
| **Deploys** | Build once per commit, smoke-test on empty Postgres, sign and verify provenance and SBOM, deploy with Kamal, poll `/version.json` and `/up` |
| **Rollbacks** | Guarded `kamal rollback` that refuses to cross breaking schema migrations |
| **Infrastructure** | OpenTofu modules for Hetzner servers, Tailscale ACLs, Cloudflare DNS, TLS, WAF, rate limit, R2 backup buckets, and GitHub rulesets |
| **Plan guard** | Allowlist check that refuses a plan that deletes or replaces a protected R2 backup resource or weakens its lock, and requires a named manual run on the default branch for one server change |
| **Databases** | One shared Postgres 18 per server with TLS 1.3, `samerole` isolation, and 3 scoped roles per app via `scripts/app-database.sh` |
| **Backups and drills** | Nightly age-encrypted `pg_dump` to locked R2 buckets in a second account, plus monthly receipt-checked restore drills |
| **Telemetry** | Shared OpenTelemetry collector shipping host metrics, container stats, app telemetry, and server auth logs |
| **Secrets** | No long-lived secrets in GitHub. CI trades OIDC tokens for Tailscale and Infisical access, then blanks exported env vars |
| **Agent skills** | Five read-only skills for preflight, diagnosis, release checks, restore drills, and maintenance |

**Stack:** GitHub Actions, OpenTofu, Kamal, Hetzner Cloud, Cloudflare, Tailscale, Infisical, Postgres 18, OpenTelemetry, age, rclone, and supercronic. Actions, container images, OpenTofu, Syft, and Kamal gems are pinned in code. Server apt packages (including Docker and Tailscale in `cloud-init.yaml`) are not pinned.

## How a commit ships

Each push to `main` passes through the same pipeline after your `ci` workflow passes. [docs/deploy-flow.md](docs/deploy-flow.md) has the full chart and edge cases.

```mermaid
flowchart LR
  C["Push to main<br/>after ci"] --> B["Build or reuse<br/>SHA image"]
  B --> S["Smoke test<br/>on empty DB"]
  S --> P["Push if new,<br/>attest if enabled"]
  P --> V["Verify attestations<br/>if enabled"]
  V --> O["Join tailnet<br/>and read secrets"]
  O --> K["kamal deploy<br/>and migrate"]
  K --> U["Drop secrets<br/>poll /up and SHA"]
```

With `attest: true` (the default), a second run for the same commit reuses the verified image and skips the push. With `attest: false`, every run builds again and skips signing and verification.

The pre-deploy hook runs migrations as `<db>_owner` in a read-only container with no Linux capabilities. `kamal-proxy` switches traffic after `/up` answers, and the workflow then polls the public `/version.json` and `/up` for HTTP 200.

## Who can reach what

Each trust boundary holds its own credentials. No service repo holds a credential for another app or for the platform. [docs/access.md](docs/access.md) lists every identity and its exact permissions.

```mermaid
flowchart TD
  USR["Visitor"] --> CF["Cloudflare: TLS, WAF, rate limit"]
  CF -- "TCP 80 and 443" --> FW["Hetzner firewall"]
  subgraph SRV["Server prod-1"]
    PX["kamal-proxy"] --> WA["App A"]
    PX --> WB["App B"]
    WA -- "DB A only" --> DB[("platform-db")]
    WB -- "DB B only" --> DB
    BA["Backup A"] -- "reads DB A" --> DB
    WA & WB -- "OTLP" --> OT["platform-otel"]
  end
  FW --> PX
  CI["CI of app A"] -- "Tailscale SSH as deploy" --> SRV
  ADM["Admin"] -- "Tailscale SSH" --> SRV
  AGT["Coding agent<br/>(tag:agent only)"] -. "denied" .-> SRV
  BA -- "age dump" --> R2[("R2 bucket A")]
  OT -- "telemetry and auth log" --> TEL["Telemetry backend"]
```

Pull request plans use read-only tokens. Applies run only on `main` inside the `infra-apply` GitHub environment. An agent on an operator machine still has that machine's access. When you run a self-hosted Infisical on its own server, servers on the tailnet cannot reach it.

## Know the limits

1. Nothing in this kit has run on real accounts yet. All checks use local containers and mock providers.
2. Each app lives in its own GitHub repo pinned by immutable repo IDs. Slipway does not support a monorepo of apps.
3. The server is the trust boundary because `deploy` is in the `docker` group (root on that server). Apps that must not reach each other need separate servers.
4. Direct ingress uses Hetzner firewall rules for Cloudflare IP ranges, not a Cloudflare Tunnel. The origin cannot prove a request came through your own zone, and UDP 41641 is open by default.
5. Artifact attestations need a public repo or GitHub Enterprise Cloud. Private repos on other plans set `attest: false` and rebuild on every run.
6. A manual deploy does not wait for `ci`. Use `first_deploy: true` only for a first deploy, a replaced server, or the deploy at the end of a restore.
7. A failed deploy can leave database migrations applied. A rollback restores code only, and a failed public poll does not roll back.
8. A restore loses all writes made after the dump, with no point-in-time recovery. Replacing or deleting a server deletes its disk and every database on it.
9. A green Healthchecks.io drill check and a red GitHub Actions job can both be true when cleanup fails after the ping.
10. Unlocking, resizing, replacing, or deleting a server needs a named manual infra run on the default branch. The plan guard sees one plan only and cannot catch manual edits or forgotten lock rules.
11. Retiring an app leaves its backup bucket, bucket lock, and lifecycle rule in Cloudflare.
12. `scripts/pin-slipway.sh` moves pins only. It does not update files that you copied from `templates/`.
13. Skills in `skills/` are read-only. Asking a person before a deploy, rollback, restore, reboot, payment, data delete, or live account change is a rule for agents (`AGENTS.md`), not a pipeline gate. The service caller template deploys by itself after `ci` passes on a push to `main`.

## Quick start

Scripts need bash 4 or newer (on macOS, run `brew install bash`), `gh`, and `jq`. The infra code needs OpenTofu 1.12 or newer.

1. **Try the local pass first.** Run the whole kit on one throwaway OrbStack machine with no cloud accounts ([tests/e2e/README.md](tests/e2e/README.md)).

   ```sh
   tests/e2e/run.sh
   ```

2. **[Set up the platform once](docs/platform-setup.md).** Follow the 26 steps to build the private infra repo, Cloudflare accounts, tailnet, Hetzner server, and shared Postgres 18.
3. **[Adopt Slipway in a new service](docs/add-an-app.md).** Preview template files with `scripts/new-app.sh` (dry run by default), then follow the 22 steps to add the app, its database roles, and its backup drill.

   ```sh
   scripts/new-app.sh --help
   ```

## Guides

| Read | When |
| --- | --- |
| [Set up the platform once](docs/platform-setup.md) | First time building the platform and private infra repo |
| [Adopt Slipway in a new service](docs/add-an-app.md) | Adding a new app repo to a server |
| [Deploy flow](docs/deploy-flow.md) | You want the full deploy flowchart and edge cases |
| [Who can do what](docs/access.md) | You want every identity, role, and trust boundary |
| [What works today](docs/status.md) | You want to see what local tests prove and what still needs live proof |
| [Security checklist](docs/security.md) | You want the 16-item hardening table of what Slipway does vs what you do |
| [App security contract](docs/app-contract.md) | You are preparing an app Dockerfile, rate limits, Turnstile, or private admin UI |
| [Alerts](docs/alerts.md) | You are wiring Healthchecks.io, UptimeRobot, backend alerts, and provider 2FA |
| [Reference](docs/reference.md) | You need the repo layout, workflow inputs, GitHub variables, or OpenTofu variables |
| [Find the OIDC subject](docs/oidc-subjects.md) | You need the immutable `OWNER@ID/REPO@ID` subject of a repo |
| [Day-two operations](docs/operations.md) | You need rollbacks, upgrades, manual backups, or named infra run diagrams |
| [Restore production](docs/restore.md) | An app database is lost or damaged and needs a dump restored |
| [Host replacement](docs/host-replacement.md) | You must unlock, resize, replace, or remove a server, or recover when Tailscale is down |
| [Cut off or retire an app](docs/retire-an-app.md) | You need to cut off an app's CI fast, or retire an app and keep its backups |
| [Secret rotation](docs/secret-rotation.md) | You need the secret inventory, expiry ledger rules, and rotation steps |
| [Self-hosted Infisical](docs/self-hosted-infisical.md) | You are adding a second app and moving secrets off Infisical Cloud |
| [Why Slipway works this way](docs/design.md) | You want the reason and public source behind each design rule |

## Commands

Start with read-only checks and dry runs.

| Command | Does |
| --- | --- |
| `scripts/check-pins.sh` | Verifies Postgres, Syft, OpenTofu, and action pins agree across files |
| `tests/docs-links.sh` | Checks relative links and heading anchors in Markdown |
| `scripts/new-app.sh <args>` | Dry-runs service template setup and prints the infra entry (no `--write`) |
| `scripts/pin-slipway.sh --repo <owner>/<repo> <sha> <target>` | Previews pin updates in a caller repo (no `--write`) |
| `tests/plan-guard.sh` | Runs the OpenTofu plan-guard unit tests locally |
| `tests/rollback-guard.sh` | Runs the migration rollback-guard unit tests locally |

Local end-to-end pass: `tests/e2e/run.sh` creates a throwaway OrbStack machine, Docker containers, images, and a work folder, and leaves them running. Remove them with the `orb delete`, `docker rm`, `docker network rm`, `docker rmi`, and `rm -rf` commands that the script prints ([tests/e2e/README.md](tests/e2e/README.md)).

These commands edit files or change live state. Read their guides and ask the owner before running them against real servers.

| Command | Guide |
| --- | --- |
| `scripts/new-app.sh --write ...` | [Adopt Slipway in a new service](docs/add-an-app.md) |
| `scripts/pin-slipway.sh --write ...` | [Day-two operations](docs/operations.md) |
| `scripts/app-database.sh <app>` | [Adopt Slipway in a new service](docs/add-an-app.md) and [Secret rotation](docs/secret-rotation.md) |
| `scripts/refresh-cloudflare-ips.sh` | [Set up the platform once](docs/platform-setup.md) |

## Work with agents

Coding agents working on this repo follow [AGENTS.md](AGENTS.md) and index the docs through [llms.txt](llms.txt). They report evidence in three parts (Declared, Observed with UTC time, and Unknown) and stop to ask the owner before any deploy, rollback, restore, reboot, payment, data delete, or live account change.

Five read-only skills live under `skills/`:

- `preflight`: checks a service repo before its first deploy or a change
- `diagnose`: gathers read-only facts from workflows, containers, and logs
- `release-check`: compares the live `/version.json` commit against `main`
- `restore-drill`: checks the newest dump age and drill job status
- `maintenance`: plans upgrades and checks rotate-by dates from your non-secret expiry ledger

## Layout

| Path | What is there |
| --- | --- |
| `.github/workflows/` | Reusable `deploy`, `rollback`, `restore-drill`, and `infra` workflows, plus `backup-image` and repo CI |
| `infra/modules/`, `infra/envs/prod/` | OpenTofu modules (server, tailnet, Cloudflare edge, R2 backups, GitHub rules) and example env |
| `templates/` | Starter files for `service`, `platform`, `infisical`, and `infra-repo` |
| `images/backup/` | Backup container image (`pg_dump`, `age`, `rclone`, `supercronic`) |
| `kamal/` | Pinned Kamal `Gemfile` and `Gemfile.lock` with gem checksums |
| `scripts/` | `new-app`, `pin-slipway`, `app-database`, `plan-guard`, `rollback-guard`, `check-pins`, and helpers |
| `skills/` | Read-only agent skills |
| `docs/` | Setup guides, operational runbooks, security docs, and design notes |
| `tests/` | Unit, contract, link, image, drill, and local OrbStack e2e tests |
| `AGENTS.md` | Rules and pre-PR check commands for coding agents |
| `CHANGELOG.md` | Pin upgrade notes and breaking changes for callers |
| `llms.txt` | Compact map of docs, workflows, scripts, and skills for agents |

## Contributing, security, and license

Found a bug or have an idea? [Open an issue](https://github.com/serhii12/slipway/issues/new/choose). Pull requests are for collaborators only for now. Read [CONTRIBUTING.md](CONTRIBUTING.md) before changing the kit, [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md) for community rules, and [CHANGELOG.md](CHANGELOG.md) before moving a pin.

Found a security problem? Do not open a public issue. Follow [SECURITY.md](SECURITY.md).

Licensed under [Apache-2.0](LICENSE).
