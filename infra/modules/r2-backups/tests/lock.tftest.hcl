# Runs with: tofu test (no Cloudflare account needed).
mock_provider "cloudflare" {}

variables {
  account_id  = "0123456789abcdef0123456789abcdef"
  bucket_name = "acme-prod-backups-shop"
}

run "default_lock_outlives_the_monthly_drill" {
  command = plan

  assert {
    condition     = cloudflare_r2_bucket_lock.this.rules[0].condition.max_age_seconds >= 35 * 86400
    error_message = "The default lock ends before the next monthly drill."
  }
}

run "rejects_a_lock_shorter_than_35_days" {
  command = plan
  variables {
    lock_days = 7
  }
  expect_failures = [var.lock_days]
}

run "rejects_expiry_before_the_lock_ends" {
  command = plan
  variables {
    lock_days   = 60
    expire_days = 40
  }
  expect_failures = [var.expire_days]
}
