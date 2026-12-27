variable "servers" {
  description = "Server names. Each server gets the tag <server_tag>-<name> as well as server_tag."
  type        = list(string)

  validation {
    condition     = alltrue([for s in var.servers : can(regex("^[a-z0-9]([a-z0-9-]{0,40}[a-z0-9])?$", s))])
    error_message = "Use DNS labels: lowercase letters, digits and dashes."
  }

  # Two roles with one tag would hold each other's access, and merge() would
  # drop one of the tag owners without an error.
  validation {
    condition = length(toset(concat(
      [var.infra_tag, var.server_tag, var.agent_tag, var.dev_tag, var.infra_ci_tag, var.infra_plan_ci_tag],
      [for s in var.servers : "${var.server_tag}-${s}"],
    ))) == 6 + length(var.servers)
    error_message = "infra_tag, server_tag, agent_tag, dev_tag, infra_ci_tag, infra_plan_ci_tag and each server's own tag <server_tag>-<name> must all be different."
  }
}

variable "infra_tag" {
  description = "Tag of the infra apply identity in Tailscale. It owns the server and CI tags. Never put it on a device."
  type        = string
  default     = "tag:slipway-infra"

  validation {
    condition     = startswith(var.infra_tag, "tag:")
    error_message = "infra_tag must start with tag:."
  }
}

variable "server_tag" {
  description = "Tag that every production server has."
  type        = string
  default     = "tag:server"

  validation {
    condition     = startswith(var.server_tag, "tag:")
    error_message = "server_tag must start with tag:."
  }
}

variable "ci_tag_prefix" {
  description = "Prefix of the per-app CI tag. App shop gets tag:ci-shop."
  type        = string
  default     = "tag:ci-"

  validation {
    condition     = startswith(var.ci_tag_prefix, "tag:")
    error_message = "ci_tag_prefix must start with tag:."
  }
}

variable "ci_apps" {
  description = <<-EOT
    App name to the GitHub repo that deploys it and the servers it runs on.
    repo is OWNER@OWNER_ID/REPO@REPO_ID, the immutable form that GitHub puts
    in the OIDC subject of repos created after 15 July 2026. Pass an app with
    its CI cut off too, with ci_enabled = false. It gets no access, and its
    repo ID still counts as taken.
  EOT
  type = map(object({
    repo       = string
    servers    = list(string)
    ci_enabled = optional(bool, true)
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

  # One repo acts for one app. The numeric ID survives a rename, so the same
  # repo under an old and a new name still collides. A cut-off app counts too.
  # Its CI can come back, and its repo would then act for two apps.
  validation {
    condition     = length(toset([for app, cfg in var.ci_apps : reverse(split("@", cfg.repo))[0]])) == length(var.ci_apps)
    error_message = "Two apps name the same repo ID. Each app needs a repo of its own."
  }

  # App shop owns the Postgres roles shop_app, shop_owner and shop_backup.
  validation {
    condition     = alltrue([for app, cfg in var.ci_apps : !can(regex("-(app|owner|backup)$", app))])
    error_message = "An app name must not end in -app, -owner or -backup. Its names would collide with the Postgres roles of another app."
  }

  validation {
    condition = alltrue([for app, cfg in var.ci_apps : !contains(concat(
      [var.infra_tag, var.server_tag, var.agent_tag, var.dev_tag, var.infra_ci_tag, var.infra_plan_ci_tag],
      [for s in var.servers : "${var.server_tag}-${s}"],
    ), "${var.ci_tag_prefix}${app}")])
    error_message = "The CI tag <ci_tag_prefix><app> of an app is already the tag of an infra runner, a server, agents or dev boxes. With the default tags, no app may be named infra or infra-plan. Rename the app or change the other tag."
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

  validation {
    condition     = startswith(var.infra_ci_tag, "tag:")
    error_message = "infra_ci_tag must start with tag:."
  }
}

variable "infra_plan_ci_tag" {
  description = "Tag of the infra plan and drift runner when it joins the tailnet to reach a self-hosted Infisical."
  type        = string
  default     = "tag:ci-infra-plan"

  validation {
    condition     = startswith(var.infra_plan_ci_tag, "tag:")
    error_message = "infra_plan_ci_tag must start with tag:."
  }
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

  validation {
    condition     = startswith(var.agent_tag, "tag:")
    error_message = "agent_tag must start with tag:."
  }
}

variable "dev_tag" {
  description = "Tag for dev boxes that agents may reach."
  type        = string
  default     = "tag:dev"

  validation {
    condition     = startswith(var.dev_tag, "tag:")
    error_message = "dev_tag must start with tag:."
  }
}

variable "overwrite_existing_policy" {
  description = "Replace a policy that was edited in the admin console. Set true once on the first apply."
  type        = bool
  default     = false
}
