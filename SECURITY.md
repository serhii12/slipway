# Security policy

## Report a vulnerability

Report it through GitHub private vulnerability reporting:

1. Open the repo's **Security** tab.
2. Click **Report a vulnerability**.
3. Or go [straight to the private advisory form](https://github.com/serhii12/slipway/security/advisories/new). You need a GitHub account.

Do not open a public issue for a vulnerability. GitHub explains the form in [Privately reporting a security vulnerability](https://docs.github.com/en/code-security/security-advisories/guidance-on-reporting-and-writing-information-about-vulnerabilities/privately-reporting-a-security-vulnerability).

### What to put in a report

- The affected file, workflow, module, or script, and the Slipway commit SHA.
- Clear steps to reproduce the issue.
- What an attacker can gain or bypass.
- Whether you saw it on local stand-ins or on real accounts.

### What to leave out

- Never include real secrets, API tokens, passwords, or age private keys.
- Never include `.tfvars`, `backend.hcl`, OpenTofu state files, or raw production logs.
- Never include real customer data or third-party account credentials.

You get a first answer within 7 days. A fix for a confirmed issue ships as a new commit on `main` and a `CHANGELOG.md` entry. No release tags exist yet.

## Scope

In scope: the reusable workflows, the backup image, the OpenTofu modules, the scripts and the templates.

Out of scope: your own fork's settings, and the third-party services that Slipway uses (Hetzner, Cloudflare, Tailscale, Infisical, GitHub). Report those to the vendor.

For what Slipway hardens today, what adopters still do themselves, and what is not verified on real accounts yet, read [docs/security.md](docs/security.md).

## How the repo is protected

Service repos pin a commit of `main`, so `main` is what an attacker would aim for. These GitHub settings guard it. They live in the repo settings, not in code, so check them after any change of owner.

- Only collaborators can open a pull request.
- `main` takes changes through a pull request only. The CI checks must pass, the branch must be up to date and every commit must be signed. Nobody can force-push or delete it, and no one bypasses the rules.
- If release tags `v*` are used, rules prevent moving or deleting them and keep releases immutable. No release tags exist yet.
- Workflows of a pull request from a fork wait for approval.
- GitHub repo settings allow actions only when pinned to a full commit SHA, and only GitHub's own actions plus `opentofu/setup-opentofu` (in `ci.yml`) and `ossf/scorecard-action` (in `scorecard.yml`).
- The workflow token is read-only by default.
- Secret scanning with push protection, Dependabot alerts, CodeQL and OpenSSF Scorecard are on.
- Dependabot waits 7 days before it proposes a new release. Nothing merges by itself.

## Supported versions

Only the newest commit on `main` gets fixes. Pin to a new commit with `scripts/pin-slipway.sh` to get them.
