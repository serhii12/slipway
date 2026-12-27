terraform {
  # The r2-backups module needs lifecycle { destroy = false }, new in 1.12.
  required_version = ">= 1.12"

  required_providers {
    hcloud     = { source = "hetznercloud/hcloud", version = "~> 1.72" }
    tailscale  = { source = "tailscale/tailscale", version = "~> 0.30" }
    cloudflare = { source = "cloudflare/cloudflare", version = "~> 5.30" }
    github     = { source = "integrations/github", version = "~> 6.13" }
  }

  # One state root for this environment, in R2 in the backup account.
  # bucket and endpoints come from backend.hcl (see backend.hcl.example).
  backend "s3" {
    key                         = "slipway/prod.tfstate"
    region                      = "auto"
    use_path_style              = true
    use_lockfile                = true
    skip_credentials_validation = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_metadata_api_check     = true
    skip_s3_checksum            = true
  }

  # The tailnet auth key sits in state, and plans hold provider inputs.
  # Both are encrypted before they leave the machine.
  encryption {
    key_provider "pbkdf2" "state" {
      passphrase = var.state_passphrase
    }
    method "aes_gcm" "state" {
      keys = key_provider.pbkdf2.state
    }
    state {
      method   = method.aes_gcm.state
      enforced = true
    }
    plan {
      method   = method.aes_gcm.state
      enforced = true
    }
  }
}

# Every provider reads its credentials from the environment, so no secret
# value is written in this code: HCLOUD_TOKEN, CLOUDFLARE_API_TOKEN,
# TAILSCALE_OAUTH_CLIENT_ID with TAILSCALE_AUDIENCE (or TAILSCALE_API_KEY), GITHUB_TOKEN.
provider "hcloud" {}

provider "tailscale" {}

provider "cloudflare" {}

provider "github" {
  owner = var.github_owner
}

# Hetzner refuses the same public key twice, so one key serves every server.
resource "hcloud_ssh_key" "operator" {
  name       = "${var.name_prefix}-operator"
  public_key = trimspace(var.operator_public_key)
}

locals {
  # Each app deploys from one repo to one server. The tailnet lets that
  # repo's CI reach that server only. An app with ci_enabled = false stays in
  # var.apps to keep its DNS record and its managed bucket. Without its entry,
  # the record is deleted and OpenTofu forgets the bucket, with its dumps in it.
  # The module gets every app, so it can refuse one repo for two of them.
  ci_apps = { for app in var.apps : app.name => { repo = app.repo, servers = [app.server], ci_enabled = app.ci_enabled } }
}

module "tailnet" {
  source = "../../modules/tailnet"

  servers                   = keys(var.servers)
  infra_tag                 = var.tailscale_tags.infra
  server_tag                = var.tailscale_tags.server
  ci_tag_prefix             = var.tailscale_tags.ci_prefix
  agent_tag                 = var.tailscale_tags.agent
  dev_tag                   = var.tailscale_tags.dev
  infra_ci_tag              = var.tailscale_tags.infra_ci
  infra_plan_ci_tag         = var.tailscale_tags.infra_plan_ci
  ci_apps                   = local.ci_apps
  slipway_repo              = var.slipway_repo
  infisical_server          = var.infisical_server
  overwrite_existing_policy = var.overwrite_existing_tailnet_policy
}

module "server" {
  source   = "../../modules/hetzner-server"
  for_each = var.servers

  name                   = each.key
  server_type            = each.value.server_type
  location               = each.value.location
  ssh_key_ids            = [hcloud_ssh_key.operator.id]
  operator_public_key    = var.operator_public_key
  server_tags            = [var.tailscale_tags.server, module.tailnet.server_tags[each.key]]
  cloudflare_ips         = var.cloudflare_ips
  allow_tailscale_direct = var.allow_tailscale_direct
  delete_protection      = each.value.delete_protection
  labels                 = { managed-by = "slipway", env = "prod" }

  # The server tags need an owner in the policy before a key can carry them.
  depends_on = [module.tailnet]
}

module "dns" {
  source = "../../modules/cloudflare-dns"

  zone_id                 = var.cloudflare_zone_id
  records                 = { for app in var.apps : app.hostname => module.server[app.server].ipv4 }
  waf_managed_ruleset     = var.waf_managed_ruleset
  rate_limit              = var.rate_limit
  origin_pull_certificate = var.origin_pull_certificate
}

# One bucket per app, so each app's R2 token, scoped to its bucket, can
# neither read nor plant another app's dumps. A self-hosted Infisical has a
# bucket of its own in the same way.
module "backups" {
  source   = "../../modules/r2-backups"
  for_each = toset(concat([for app in var.apps : app.name], var.infisical_server != "" ? ["infisical"] : []))

  account_id  = var.cloudflare_backup_account_id
  bucket_name = "${var.backup_bucket_prefix}-${each.key}"
}

module "github" {
  source = "../../modules/github-repo"
  count  = length(var.github_repositories) > 0 ? 1 : 0

  repositories = var.github_repositories
}
