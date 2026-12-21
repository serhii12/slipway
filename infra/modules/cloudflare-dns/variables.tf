variable "zone_id" {
  description = "Cloudflare zone ID of the traffic account."
  type        = string
}

variable "records" {
  description = "Host name to IPv4 address, one A record each."
  type        = map(string)
}

variable "waf_managed_ruleset" {
  description = "Managed WAF ruleset: free (Cloudflare Free Managed Ruleset, every plan) or full (Cloudflare Managed Ruleset, Pro plan or higher)."
  type        = string
  default     = "free"

  validation {
    condition     = contains(["free", "full"], var.waf_managed_ruleset)
    error_message = "Use free or full."
  }
}

variable "rate_limit" {
  description = "Edge rate limit per visitor IP. The defaults fit the Free plan. Null removes the rule."
  type = object({
    paths               = optional(list(string), ["/"])
    requests_per_period = optional(number, 300)
    period              = optional(number, 10)
    mitigation_timeout  = optional(number, 10)
  })
  default = {}

  validation {
    condition = var.rate_limit == null ? true : (
      length(var.rate_limit.paths) > 0 &&
      alltrue([for p in var.rate_limit.paths : can(regex("^/[^\"\\\\]*$", p))])
    )
    error_message = "Give at least one path prefix. Each starts with / and has no quote or backslash."
  }

  validation {
    condition     = var.rate_limit == null ? true : var.rate_limit.requests_per_period >= 1
    error_message = "requests_per_period must be 1 or more."
  }

  # Cloudflare accepts only these values. The Free plan allows 10 alone,
  # Pro up to 60 s periods and 1 h timeouts, Business up to 10 min and 1 day.
  validation {
    condition = var.rate_limit == null ? true : (
      contains([10, 15, 20, 30, 40, 45, 60, 90, 120, 180, 240, 300, 480, 600, 900, 1200, 1800, 2400, 3600, 65535, 86400], var.rate_limit.period) &&
      contains([10, 15, 20, 30, 40, 45, 60, 90, 120, 180, 240, 300, 480, 600, 900, 1200, 1800, 2400, 3600, 65535, 86400], var.rate_limit.mitigation_timeout)
    )
    error_message = "period and mitigation_timeout must be values that Cloudflare supports, for example 10, 60, 600 or 3600."
  }
}

variable "origin_pull_certificate" {
  description = "Leaf client certificate and key, in PEM, that Cloudflare presents to the origin (zone-level Authenticated Origin Pulls). Null leaves it off. It protects nothing until the origin verifies it. See docs/design.md."
  type = object({
    certificate = string
    private_key = string
  })
  default   = null
  sensitive = true
}
