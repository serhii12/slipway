# Security policy

## Report a vulnerability

Report it through GitHub private vulnerability reporting:

1. Open the repo's **Security** tab.
2. Click **Report a vulnerability**.
3. Describe the issue, the affected file or workflow, and the steps to reproduce it.

Do not open a public issue for a vulnerability.

You get a first answer within 7 days. A fix for a confirmed issue ships as a new commit and a release note.

## Scope

In scope: the reusable workflows, the backup image, the OpenTofu modules, the scripts and the templates.

Out of scope: your own fork's settings, and the third-party services that Slipway uses (Hetzner, Cloudflare, Tailscale, Infisical, GitHub). Report those to the vendor.

## Supported versions

Only the newest commit on `main` gets fixes. Pin to a new commit with `scripts/pin-slipway.sh` to get them.
