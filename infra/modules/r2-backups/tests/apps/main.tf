# Calls the module as infra/envs/prod does, because one app leaves through the
# for_each of the caller.
terraform {
  required_providers {
    cloudflare = { source = "cloudflare/cloudflare", version = "~> 5.30" }
  }
}

variable "apps" {
  type = set(string)
}

module "backups" {
  source   = "../.."
  for_each = var.apps

  account_id  = "0123456789abcdef0123456789abcdef"
  bucket_name = "acme-prod-backups-${each.key}"
}

output "buckets" {
  value = [for app, b in module.backups : b.bucket_name]
}
