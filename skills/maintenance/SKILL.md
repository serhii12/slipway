---
name: maintenance
description: Plan routine maintenance for a Slipway server and its apps (updates, Kamal upgrade, certificate and secret dates, disk). Use monthly or before an upgrade. Proposes steps and waits for approval before each change.
allowed-tools: Read Grep Bash(gh run list:*) Bash(kamal app details:*) Bash(kamal proxy details:*) Bash(kamal server exec --help:*)
---

# Maintenance

Use `curl` for GET requests only. Never pass `-X`, `-d`, `--data`, `-F`, `-T` or `--upload-file`. `curl` is not pre-approved, so the owner approves each call.

First collect facts. Then write a plan. Run no step until the owner approves it.

Facts to collect:

1. Kamal version pinned in the deploy workflow and in each app.
2. The kamal-proxy version that `kamal proxy details` reports.
3. The rotate-by dates that fall in the next 30 days. Read them from the non-secret expiry ledger in the private infra repo (if one exists) and compare against the intervals in `docs/secret-rotation.md`. Never run `infisical` and never read secret values. If no ledger exists, report rotate-by dates as `Unknown`.
4. The expiry date of the Cloudflare Origin CA certificate.
5. The last nightly drift run of the infra workflow and its result.
6. The last infra apply on `main` and its result. A failed one can mean that a merged server change still waits for its manual run.
7. Every server with `delete_protection = false` in `servers`, and every app with `ci_enabled: false`. Each should have a reason.
8. The last restore drill run per app.

Plan rules:

- One change per step, with the command and how to undo it.
- After a Kamal upgrade, plan `kamal proxy reboot` once per server.
- Replace a broken host. Do not repair it. Use `docs/host-replacement.md`. It also resizes and removes a server.
- Plan one server change at a time. Each needs a manual infra run on the default branch that names the server, and other infra applies fail until that run is done. A replacement or a delete needs an `unlock_server` run first, and the plan guard checks it.
- After a resize, plan a check that the server runs. The provider has no step that powers it on again.
- Retire an app with `docs/retire-an-app.md`.
- A Postgres minor upgrade reboots `platform-db`, which stops the database of every app on that server. Plan it for a quiet hour, after a fresh dump of each app.
- A self-hosted Infisical upgrade follows `docs/self-hosted-infisical.md`, section Upgrades.

Stop and ask before any deploy, rollback, reboot, restore, payment, data delete or live account change.
