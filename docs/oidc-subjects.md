# Find the OIDC subject of a repo

GitHub gives repos created after 15 July 2026 an OIDC subject that holds the owner ID and the repo ID. The names can change, but the IDs cannot. Every caller repo trust rule in Slipway uses this form. The `job_workflow_ref` claim still names the Slipway repo by owner and name.

1. Read the IDs of the repo:

   ```sh
   gh api repos/OWNER/REPO --jq '"\(.owner.login)@\(.owner.id)/\(.name)@\(.id)"'
   ```

   It prints `OWNER@OWNER_ID/REPO@REPO_ID`. The `repo` field of each app in `apps.auto.tfvars.json` takes this value.

2. Compare it with the prefix that GitHub reports. Infisical's GitHub guide reads it from the field `sub_claim_prefix` of this call:

   ```sh
   gh api repos/OWNER/REPO/actions/oidc/customization/sub
   ```

3. Use these subjects:

   | Job | Subject |
   |---|---|
   | Service repo on `main` | `repo:OWNER@OWNER_ID/REPO@REPO_ID:ref:refs/heads/main` |
   | Infra apply | `repo:OWNER@OWNER_ID/INFRA@INFRA_ID:environment:infra-apply` |
   | Infra plan and drift | `repo:OWNER@OWNER_ID/INFRA@INFRA_ID:*` |

A repo created before 15 July 2026 keeps the old form `repo:OWNER/REPO:...` until you opt in. Opt in with `use_immutable_subject` on `PUT /repos/OWNER/REPO/actions/oidc/customization/sub`, or in the repo's OIDC settings.

Only the plan subject has a wildcard, and only after the repo ID. The plan identities hold read-only tokens, and pull requests must use them.
