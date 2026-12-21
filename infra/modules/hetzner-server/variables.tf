variable "name" {
  description = "Server name. It is also the tailnet MagicDNS name that Kamal uses."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.name))
    error_message = "Use a DNS label: lowercase letters, digits and dashes."
  }
}

variable "server_type" {
  description = "Hetzner server type, for example cx33 or cpx22."
  type        = string
}

variable "location" {
  description = "Hetzner location, for example nbg1."
  type        = string
}

variable "image" {
  description = "Server image."
  type        = string
  default     = "ubuntu-24.04"
}

variable "ssh_key_ids" {
  description = "Hetzner SSH key IDs. Hetzner refuses the same public key twice, so the caller creates the key once."
  type        = list(string)
}

variable "operator_public_key" {
  description = "Public SSH key of the operator, for OpenSSH when Tailscale SSH is off. Nothing else has a key on the server."
  type        = string
}

variable "server_tags" {
  description = "Tailscale tags for the server: the shared server tag and the server's own tag, which the tailnet module gives."
  type        = list(string)

  validation {
    condition     = length(var.server_tags) > 0 && alltrue([for t in var.server_tags : startswith(t, "tag:")])
    error_message = "Give at least one tag, each starting with tag:."
  }
}

variable "cloudflare_ips" {
  description = "Cloudflare IP ranges. Refresh them with scripts/refresh-cloudflare-ips.sh."
  type = object({
    ipv4 = list(string)
    ipv6 = list(string)
  })

  validation {
    condition     = length(var.cloudflare_ips.ipv4) > 0 && length(var.cloudflare_ips.ipv6) > 0
    error_message = "An empty list closes the web ports for every visitor."
  }
}

variable "allow_tailscale_direct" {
  description = "Open UDP 41641 so Tailscale can build direct paths."
  type        = bool
  default     = true
}

variable "labels" {
  description = "Hetzner labels."
  type        = map(string)
  default     = {}
}
