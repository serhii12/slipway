terraform {
  # Older releases do not know lifecycle { destroy = false }.
  required_version = ">= 1.12"
  required_providers {
    cloudflare = { source = "cloudflare/cloudflare", version = "~> 5.30" }
  }
}

# No plan may delete a backup, so all three resources set destroy = false.
# When an app leaves the caller's for_each, OpenTofu forgets them, and the
# bucket, its dumps and its lock stay in Cloudflare. prevent_destroy cannot do
# this. It makes every plan without the app fail, and next to destroy = false
# it has no effect.
resource "cloudflare_r2_bucket" "this" {
  account_id = var.account_id
  name       = var.bucket_name

  lifecycle {
    destroy = false
  }
}

# R2 has no object versioning. The lock blocks delete and overwrite of each
# dump, so a stolen R2 key cannot wipe the dumps of the last lock_days.
# Only a token that can edit bucket configuration can remove the lock, and
# only the infra apply identity holds one.
resource "cloudflare_r2_bucket_lock" "this" {
  account_id  = var.account_id
  bucket_name = cloudflare_r2_bucket.this.name
  rules = [{
    id      = "keep-${var.lock_days}-days"
    enabled = true
    condition = {
      type            = "Age"
      max_age_seconds = var.lock_days * 86400
    }
  }]

  # Without the lock, a stolen R2 key can delete every dump, even though the
  # bucket itself stays.
  lifecycle {
    destroy = false
  }
}

# A lock wins over a lifecycle rule, so expiry never removes a locked dump.
resource "cloudflare_r2_bucket_lifecycle" "this" {
  account_id  = var.account_id
  bucket_name = cloudflare_r2_bucket.this.name
  rules = [
    {
      id         = "expire-after-${var.expire_days}-days"
      enabled    = true
      conditions = { prefix = "" }
      delete_objects_transition = {
        condition = {
          type    = "Age"
          max_age = var.expire_days * 86400
        }
      }
    },
    {
      id         = "abort-stale-uploads"
      enabled    = true
      conditions = { prefix = "" }
      abort_multipart_uploads_transition = {
        condition = {
          type    = "Age"
          max_age = 86400
        }
      }
    },
  ]

  # The dumps of a retired app must still expire.
  lifecycle {
    destroy = false
  }
}
