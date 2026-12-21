variable "servers" {
  description = "Server names. Each server gets the tag <server_tag>-<name> as well as server_tag."
  type        = list(string)

  validation {
    condition     = alltrue([for s in var.servers : can(regex("^[a-z0-9]([a-z0-9-]{0,40}[a-z0-9])?$", s))])
    error_message = "Use DNS labels: lowercase letters, digits and dashes."
  }
}

variable "infra_tag" {
  description = "Tag of the infra apply identity in Tailscale. It owns the server and CI tags. Never put it on a device."
  type        = string
  default     = "tag:slipway-infra"
}

variable "server_tag" {
  description = "Tag that every production server has."
  type        = string
  default     = "tag:server"
}

variable "ci_tag_prefix" {
  description = "Prefix of the per-app CI tag. App shop gets tag:ci-shop."
  type        = string
  default     = "tag:ci-"
}

variable "ci_apps" {
  description = <<-EOT
    App name to the GitHub repo that deploys it and the servers it runs on.
    repo is OWNER@OWNER_ID/REPO@REPO_ID, the immutable form that GitHub puts
    in the OIDC subject of repos created after 15 July 2026.
  EOT
  type = map(object({
    repo    = string
    servers = list(string)
  }))
  default = {}

  # A wildcard or a name without its ID would let another repo, or a repo
  # that takes over a deleted name, mint keys for this tag.
  validation {
    condition = alltrue([for app, cfg in var.ci_apps :
      can(regex("^[a-z][a-z0-9-]{0,39}$", app)) &&
      can(regex("^[A-Za-z0-9-]+@[0-9]+/[A-Za-z0-9._-]+@[0-9]+$", cfg.repo))
    ])
    error_message = "Each app name is lowercase letters, digits and dashes. Each repo is OWNER@OWNER_ID/REPO@REPO_ID with numeric IDs and no wildcard."
  }

  validation {
    condition     = alltrue([for app, cfg in var.ci_apps : length(cfg.servers) > 0 && alltrue([for s in cfg.servers : contains(var.servers, s)])])
    error_message = "Each app needs at least one server, and every server must be in servers."
  }

  # An app's CI is root on the app's server, through the docker group. On the
  # Infisical server it could read every app's secrets.
  validation {
    condition     = alltrue([for app, cfg in var.ci_apps : !contains(cfg.servers, var.infisical_server)])
    error_message = "No app may run on the server of the self-hosted Infisical."
  }
}

variable "infisical_server" {
  description = "Name of the server that runs a self-hosted Infisical. Empty means Infisical Cloud. docs/self-hosted-infisical.md."
  type        = string
  default     = ""

  validation {
    condition     = var.infisical_server == "" || contains(var.servers, var.infisical_server)
    error_message = "infisical_server must be one of servers."
  }
}

variable "infra_ci_tag" {
  description = "Tag of the infra apply runner when it joins the tailnet to reach a self-hosted Infisical."
  type        = string
  default     = "tag:ci-infra"
}

variable "infra_plan_ci_tag" {
  description = "Tag of the infra plan and drift runner when it joins the tailnet to reach a self-hosted Infisical."
  type        = string
  default     = "tag:ci-infra-plan"
}

variable "slipway_repo" {
  description = "OWNER/REPO of the Slipway repo. Only its reusable workflows may join the tailnet as an app's CI."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.slipway_repo))
    error_message = "Use OWNER/REPO, with no wildcard."
  }
}

variable "deploy_user" {
  description = "Unix user that Kamal and the drill log in as."
  type        = string
  default     = "deploy"
}

variable "agent_tag" {
  description = "Tag for coding agents."
  type        = string
  default     = "tag:agent"
}

variable "dev_tag" {
  description = "Tag for dev boxes that agents may reach."
  type        = string
  default     = "tag:dev"
}

variable "overwrite_existing_policy" {
  description = "Replace a policy that was edited in the admin console. Set true once on the first apply."
  type        = bool
  default     = false
}
