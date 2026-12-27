terraform {
  required_version = ">= 1.10"
  required_providers {
    tailscale = { source = "tailscale/tailscale", version = "~> 0.30" }
  }
}

locals {
  # A cut-off app is in var.ci_apps for the checks there only.
  ci_apps = { for app, cfg in var.ci_apps : app => cfg if cfg.ci_enabled }

  server_tags = { for s in var.servers : s => "${var.server_tag}-${s}" }
  ci_tags     = { for app, _ in local.ci_apps : app => "${var.ci_tag_prefix}${app}" }

  # The infra identity holds infra_tag and so may mint keys for the tags it
  # owns. No device carries infra_tag, and no device tag owns another tag,
  # so a server or a CI node can never claim another server's tag.
  infra_ci_tags = [var.infra_ci_tag, var.infra_plan_ci_tag]
  managed_tags  = concat([var.server_tag], values(local.server_tags), values(local.ci_tags), local.infra_ci_tags)

  # A self-hosted Infisical listens on its server's tailnet address only. Every
  # runner that reads secrets joins the tailnet first. Servers get their secrets
  # from CI at deploy time, so a stolen server must not reach Infisical.
  infisical         = var.infisical_server != ""
  infisical_tag     = local.infisical ? local.server_tags[var.infisical_server] : ""
  infisical_readers = concat(values(local.ci_tags), local.infra_ci_tags)

  policy = {
    tagOwners = merge(
      {
        (var.infra_tag) = ["autogroup:admin"]
        (var.agent_tag) = ["autogroup:admin"]
        (var.dev_tag)   = ["autogroup:admin"]
      },
      { for tag in local.managed_tags : tag => ["autogroup:admin", var.infra_tag] },
    )

    # Each app's CI reaches port 22 on its own servers only. Tailscale SSH
    # needs both this network grant and the ssh rule below.
    grants = concat(
      [
        { src = ["autogroup:admin"], dst = [var.server_tag], ip = ["tcp:22"] },
        { src = ["autogroup:admin"], dst = [var.dev_tag], ip = ["*"] },
        # Coding agents work on dev boxes only, so a prompt injection cannot reach production.
        { src = [var.agent_tag], dst = [var.dev_tag], ip = ["*"] },
      ],
      local.infisical ? [
        { src = concat(["autogroup:admin"], local.infisical_readers), dst = [local.infisical_tag], ip = ["tcp:443"] },
      ] : [],
      [for app, cfg in local.ci_apps : {
        src = [local.ci_tags[app]]
        dst = [for s in cfg.servers : local.server_tags[s]]
        ip  = ["tcp:22"]
      }],
    )

    # Tailscale SSH: the tailnet identity is the login, so no SSH key exists
    # to leak. The deploy user is in the docker group, which is root on that
    # server. That is why an app's CI may log in only where the app runs.
    ssh = concat(
      [
        { action = "accept", src = ["autogroup:admin"], dst = [var.server_tag], users = [var.deploy_user] },
        # A person, never CI, gets root, and must sign in again every 12 hours.
        { action = "check", src = ["autogroup:admin"], dst = [var.server_tag], users = ["root"] },
      ],
      [for app, cfg in local.ci_apps : {
        action = "accept"
        src    = [local.ci_tags[app]]
        dst    = [for s in cfg.servers : local.server_tags[s]]
        users  = [var.deploy_user]
      }],
    )

    # The provider checks these tests at plan time, so a policy edit that
    # opens the database, lets agents reach production or lets one app's
    # CI reach another app's server fails before apply.
    tests = concat(
      [{
        src    = var.agent_tag
        accept = ["${var.dev_tag}:22"]
        deny   = ["${var.server_tag}:22", "${var.server_tag}:443", "${var.server_tag}:5432"]
      }],
      [for app, cfg in local.ci_apps : {
        src    = local.ci_tags[app]
        accept = [for s in cfg.servers : "${local.server_tags[s]}:22"]
        deny = concat(
          [for s in var.servers : "${local.server_tags[s]}:22" if !contains(cfg.servers, s)],
          [for s in cfg.servers : "${local.server_tags[s]}:5432"],
          [for s in cfg.servers : "${local.server_tags[s]}:443"],
          ["${var.dev_tag}:22"],
        )
      }],
      local.infisical ? [for tag in local.infra_ci_tags : {
        src    = tag
        accept = ["${local.infisical_tag}:443"]
        deny   = [for s in var.servers : "${local.server_tags[s]}:22"]
      }] : [],
      local.infisical ? [for app, _ in local.ci_apps : {
        src    = local.ci_tags[app]
        accept = ["${local.infisical_tag}:443"]
        deny   = ["${local.infisical_tag}:22", "${local.infisical_tag}:5432"]
      }] : [],
      local.infisical ? [{
        src  = var.server_tag
        deny = ["${local.infisical_tag}:443"]
      }] : [],
    )

    sshTests = [for app, cfg in local.ci_apps : {
      src    = local.ci_tags[app]
      dst    = [for s in cfg.servers : local.server_tags[s]]
      accept = [var.deploy_user]
      deny   = ["root"]
    }]
  }
}

resource "tailscale_acl" "this" {
  acl                        = jsonencode(local.policy)
  overwrite_existing_content = var.overwrite_existing_policy
}

# One identity per app. Each trusts one repo, by its immutable IDs, on
# main, and only inside a Slipway reusable workflow. It can mint keys for
# its own tag only, and that tag reaches only the app's servers.
resource "tailscale_federated_identity" "ci" {
  for_each = local.ci_apps

  description = "slipway CI ${each.key}"
  issuer      = "https://token.actions.githubusercontent.com"
  subject     = "repo:${each.value.repo}:ref:refs/heads/main"
  scopes      = ["auth_keys"]
  tags        = [local.ci_tags[each.key]]
  custom_claim_rules = {
    job_workflow_ref = "${var.slipway_repo}/.github/workflows/*@*"
  }

  depends_on = [tailscale_acl.this]
}
