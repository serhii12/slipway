variable "state_passphrase" {
  description = "Encrypts state and plans. Set TF_VAR_state_passphrase from Infisical. Never commit it."
  type        = string
  sensitive   = true

  validation {
    condition     = length(var.state_passphrase) >= 16
    error_message = "Use at least 16 characters."
  }
}

variable "name_prefix" {
  description = "Prefix for shared resource names."
  type        = string
  default     = "slipway"
}

variable "servers" {
  description = "Server name to type and location. The name is also the tailnet host name in each app's config/deploy.yml."
  type = map(object({
    server_type = string
    location    = string
  }))
}

variable "apps" {
  description = "One entry per app: its Kamal service name, public host name, server, and the repo that deploys it as OWNER@OWNER_ID/REPO@REPO_ID."
  type = list(object({
    name     = string
    hostname = string
    server   = string
    repo     = string
  }))
  default = []
}

variable "infisical_server" {
  description = "Name of the server in servers that runs a self-hosted Infisical. Empty means Infisical Cloud. No app may run there. See docs/self-hosted-infisical.md."
  type        = string
  default     = ""

  # Its backup bucket is <prefix>-infisical, so no app may take that name.
  validation {
    condition     = var.infisical_server == "" || alltrue([for app in var.apps : app.name != "infisical"])
    error_message = "An app named infisical would share the bucket of the self-hosted Infisical."
  }
}

variable "operator_public_key" {
  description = "Public SSH key of the operator."
  type        = string
}

variable "tailscale_tags" {
  description = "Tailscale tags: the infra identity, servers, coding agents, dev boxes, and the prefix of each app's CI tag."
  type = object({
    infra     = string
    server    = string
    ci_prefix = string
    agent     = string
    dev       = string
  })
  default = {
    infra     = "tag:slipway-infra"
    server    = "tag:server"
    ci_prefix = "tag:ci-"
    agent     = "tag:agent"
    dev       = "tag:dev"
  }
}

variable "slipway_repo" {
  description = "OWNER/REPO of the Slipway repo that the service repos call. Only its reusable workflows may join the tailnet as CI."
  type        = string
}

variable "overwrite_existing_tailnet_policy" {
  description = "Set true once on the first apply to take over the default policy."
  type        = bool
  default     = false
}

variable "allow_tailscale_direct" {
  description = "Open UDP 41641 for direct Tailscale paths."
  type        = bool
  default     = true
}

variable "cloudflare_ips" {
  description = "Cloudflare IP ranges, kept in cloudflare-ips.auto.tfvars.json by scripts/refresh-cloudflare-ips.sh."
  type = object({
    ipv4 = list(string)
    ipv6 = list(string)
  })
}

variable "cloudflare_zone_id" {
  description = "Zone ID in the Cloudflare account that serves traffic."
  type        = string
}

variable "waf_managed_ruleset" {
  description = "free runs the Cloudflare Free Managed Ruleset on any plan. full runs the Cloudflare Managed Ruleset and needs the Pro plan or higher."
  type        = string
  default     = "free"
}

variable "rate_limit" {
  description = "Edge rate limit per visitor IP. The defaults fit the Free plan. Null removes the rule. See modules/cloudflare-dns."
  type = object({
    paths               = optional(list(string), ["/"])
    requests_per_period = optional(number, 300)
    period              = optional(number, 10)
    mitigation_timeout  = optional(number, 10)
  })
  default = {}
}

variable "origin_pull_certificate" {
  description = "Zone-level Authenticated Origin Pulls certificate and key in PEM. Set TF_VAR_origin_pull_certificate from Infisical. Null leaves it off."
  type = object({
    certificate = string
    private_key = string
  })
  default   = null
  sensitive = true
}

variable "cloudflare_backup_account_id" {
  description = "Account ID of the Cloudflare account that holds backups and state."
  type        = string
}

variable "backup_bucket_prefix" {
  description = "Prefix of the per-app R2 buckets. App shop gets <prefix>-shop, which its backup accessory sets in R2_BUCKET."
  type        = string
}

variable "github_owner" {
  description = "GitHub user or organization that owns the service repos."
  type        = string
  default     = null
}

variable "github_repositories" {
  description = "Service repos whose default branch gets the ruleset. Empty skips the GitHub provider work."
  type = map(object({
    required_checks    = list(string)
    required_approvals = optional(number, 0)
  }))
  default = {}
}
