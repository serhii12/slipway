output "servers" {
  description = "Public addresses per server."
  value       = { for name, s in module.server : name => { ipv4 = s.ipv4, ipv6 = s.ipv6 } }
}

output "ts_client_ids" {
  description = "App name to TS_CLIENT_ID, a variable in that app's repo."
  value       = module.tailnet.ci_client_ids
}

output "ts_audiences" {
  description = "App name to TS_AUDIENCE, a variable in that app's repo."
  value       = module.tailnet.ci_audiences
}

output "backup_buckets" {
  description = "App name to its R2 bucket, the R2_BUCKET of its backup accessory."
  value       = { for app in keys(module.backups) : app => "${var.backup_bucket_prefix}-${app}" }
}
