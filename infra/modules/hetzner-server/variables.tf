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

  validation {
    condition     = var.image == "ubuntu-24.04"
    error_message = "Use ubuntu-24.04. cloud-init.yaml installs Docker and Tailscale from the repositories for Ubuntu 24.04 (noble), so another image needs a change there first."
  }
}

variable "ssh_key_ids" {
  description = "Hetzner SSH key IDs. Hetzner refuses the same public key twice, so the caller creates the key once."
  type        = list(string)
}

variable "operator_public_key" {
  description = "Public SSH key of the operator, for OpenSSH when Tailscale SSH is off. Nothing else has a key on the server."
  type        = string

  # cloud-init is YAML, so a second line in the key would become configuration
  # on the new server.
  validation {
    condition     = can(regex("^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\\.com|sk-ecdsa-sha2-nistp256@openssh\\.com) [A-Za-z0-9+/]+={0,2}( [^\\r\\n]*)?$", var.operator_public_key))
    error_message = "Use one line of an OpenSSH public key file, with no newline: a key type such as ssh-ed25519, the key, and an optional comment."
  }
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

variable "delete_protection" {
  description = "Hetzner refuses to delete or rebuild the server. Before you replace or remove the server, set it to false. A manual run of the infra workflow with unlock_server applies it."
  type        = bool
  default     = true
}

variable "labels" {
  description = "Hetzner labels."
  type        = map(string)
  default     = {}
}
