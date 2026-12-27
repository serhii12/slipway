# Runs with: tofu test (no account and no state backend needed).
mock_provider "hcloud" {
  # The server takes the firewall ID as a number, and the default mock is a word.
  mock_resource "hcloud_firewall" {
    defaults = { id = "7" }
  }
}
mock_provider "tailscale" {}
mock_provider "cloudflare" {}
mock_provider "github" {}

variables {
  state_passphrase             = "not-a-real-passphrase"
  operator_public_key          = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5 operator"
  slipway_repo                 = "acme/slipway"
  cloudflare_zone_id           = "0123456789abcdef0123456789abcdef"
  cloudflare_backup_account_id = "0123456789abcdef0123456789abcdef"
  backup_bucket_prefix         = "acme-prod-backups"
  infisical_server             = ""
  github_owner                 = null
  github_repositories          = {}
  servers = {
    prod-1 = { server_type = "cpx22", location = "hel1" }
  }
  apps = [
    { name = "shop", hostname = "shop.example.com", server = "prod-1", repo = "acme@11/shop@22" },
    { name = "blog", hostname = "blog.example.com", server = "prod-1", repo = "acme@11/blog@33", ci_enabled = false },
  ]
}

run "an_app_with_ci_off_keeps_its_bucket_and_loses_its_identity" {
  command = plan

  assert {
    condition     = keys(output.ts_client_ids) == ["shop"]
    error_message = "An app with ci_enabled = false still has a CI identity."
  }
  assert {
    condition     = keys(output.backup_buckets) == ["blog", "shop"]
    error_message = "An app with ci_enabled = false loses its backup bucket, so OpenTofu no longer manages it."
  }
}

run "the_plan_builds_with_ci_off_for_every_app" {
  command = plan
  variables {
    apps = [{ name = "blog", hostname = "blog.example.com", server = "prod-1", repo = "acme@11/blog@33", ci_enabled = false }]
  }

  assert {
    condition     = length(output.ts_client_ids) == 0
    error_message = "A CI identity is left."
  }
}

run "rejects_an_app_name_that_ends_like_a_postgres_role" {
  command = plan
  variables {
    apps = [{ name = "shop-backup", hostname = "shop.example.com", server = "prod-1", repo = "acme@11/shop@22" }]
  }
  expect_failures = [var.apps]
}

run "rejects_two_apps_with_one_name_even_when_one_is_cut_off" {
  command = plan
  variables {
    apps = [
      { name = "shop", hostname = "shop.example.com", server = "prod-1", repo = "acme@11/shop@22" },
      { name = "shop", hostname = "old.example.com", server = "prod-1", repo = "acme@11/old@33", ci_enabled = false },
    ]
  }
  expect_failures = [var.apps]
}

run "rejects_the_repo_of_a_cut_off_app_for_a_second_app" {
  command = plan
  variables {
    apps = [
      { name = "shop", hostname = "shop.example.com", server = "prod-1", repo = "acme@11/shop@22" },
      { name = "blog", hostname = "blog.example.com", server = "prod-1", repo = "acme@11/shop-old@22", ci_enabled = false },
    ]
  }
  expect_failures = [var.apps]
}

run "rejects_a_cut_off_app_on_the_infisical_server" {
  command = plan
  variables {
    infisical_server = "prod-1"
    apps             = [{ name = "shop", hostname = "shop.example.com", server = "prod-1", repo = "acme@11/shop@22", ci_enabled = false }]
  }
  expect_failures = [var.infisical_server]
}

run "rejects_repositories_without_an_owner" {
  command = plan
  variables {
    github_repositories = { shop = { required_checks = ["go"] } }
  }
  expect_failures = [var.github_owner]
}

run "rejects_a_second_line_in_the_operator_key" {
  command = plan
  variables {
    operator_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5 operator\nruncmd: [reboot]"
  }
  expect_failures = [var.operator_public_key]
}
