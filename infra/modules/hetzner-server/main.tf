terraform {
  required_version = ">= 1.10"
  required_providers {
    hcloud    = { source = "hetznercloud/hcloud", version = "~> 1.72" }
    tailscale = { source = "tailscale/tailscale", version = "~> 0.30" }
  }
}

# The key lands in user_data, server metadata and state, so it is single-use
# and dies in one hour. The provider default expiry is 90 days.
resource "tailscale_tailnet_key" "this" {
  description         = "first boot of ${var.name}"
  reusable            = false
  ephemeral           = false
  preauthorized       = true
  expiry              = 3600
  recreate_if_invalid = "never"
  tags                = var.server_tags
}

# Docker writes its own iptables rules and skips UFW, so this provider
# firewall is the only public boundary. Hetzner drops unmatched inbound traffic.
resource "hcloud_firewall" "web" {
  name   = "${var.name}-web-from-cloudflare"
  labels = var.labels

  rule {
    description = "HTTP from Cloudflare"
    direction   = "in"
    protocol    = "tcp"
    port        = "80"
    source_ips  = concat(var.cloudflare_ips.ipv4, var.cloudflare_ips.ipv6)
  }

  rule {
    description = "HTTPS from Cloudflare"
    direction   = "in"
    protocol    = "tcp"
    port        = "443"
    source_ips  = concat(var.cloudflare_ips.ipv4, var.cloudflare_ips.ipv6)
  }

  # Lets Tailscale build direct paths. DERP relays work without it.
  dynamic "rule" {
    for_each = var.allow_tailscale_direct ? [1] : []
    content {
      description = "Tailscale direct connections"
      direction   = "in"
      protocol    = "udp"
      port        = "41641"
      source_ips  = ["0.0.0.0/0", "::/0"]
    }
  }
}

resource "hcloud_server" "this" {
  name         = var.name
  image        = var.image
  server_type  = var.server_type
  location     = var.location
  backups      = true
  ssh_keys     = var.ssh_key_ids
  firewall_ids = [hcloud_firewall.web.id]
  labels       = var.labels

  # The shared Postgres lives on this disk. Hetzner requires the same value for both.
  delete_protection  = var.delete_protection
  rebuild_protection = var.delete_protection

  user_data = templatefile("${path.module}/cloud-init.yaml", {
    hostname     = var.name
    ts_auth_key  = tailscale_tailnet_key.this.key
    operator_key = trimspace(var.operator_public_key)
  })

  public_net {
    ipv4_enabled = true
    ipv6_enabled = true
  }

  # A user_data change would force a new server, and the key inside it is
  # dead after an hour anyway. Rebuild on purpose with -replace on both
  # the key and the server (docs/host-replacement.md).
  #
  # A rotated operator key gets a new Hetzner ID, and an ssh_keys change also
  # forces a new server, which would delete every database on the disk. So an
  # existing server keeps the old key in authorized_keys until an operator
  # changes it there by hand.
  lifecycle {
    ignore_changes = [user_data, ssh_keys]
  }
}
