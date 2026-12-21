output "ipv4" {
  description = "Public IPv4 address. DNS records point here."
  value       = hcloud_server.this.ipv4_address
}

output "ipv6" {
  description = "Public IPv6 address."
  value       = hcloud_server.this.ipv6_address
}

output "id" {
  description = "Hetzner server ID."
  value       = hcloud_server.this.id
}
