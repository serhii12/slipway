output "ci_client_ids" {
  description = "App name to TS_CLIENT_ID. Set it as a variable in that app's repo."
  value       = { for app, id in tailscale_federated_identity.ci : app => id.id }
}

output "ci_audiences" {
  description = "App name to TS_AUDIENCE. Set it as a variable in that app's repo."
  value       = { for app, id in tailscale_federated_identity.ci : app => id.audience }
}

output "server_tags" {
  description = "Server name to its own tag. The server module puts it on the server's auth key."
  value       = local.server_tags
}
