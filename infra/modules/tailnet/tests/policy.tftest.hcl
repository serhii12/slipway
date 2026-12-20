# Runs with: tofu test (no Tailscale account needed).
mock_provider "tailscale" {}

variables {
  servers      = ["prod-1", "prod-2"]
  slipway_repo = "acme/slipway"
  ci_apps = {
    shop = { repo = "acme@11/shop@22", servers = ["prod-1"] }
    blog = { repo = "acme@11/blog@33", servers = ["prod-2"] }
  }
}

run "each_apps_ci_reaches_and_logs_in_to_its_own_server_only" {
  command = plan

  assert {
    condition     = [for g in jsondecode(tailscale_acl.this.acl).grants : g.dst if g.src == ["tag:ci-shop"]] == [["tag:server-prod-1"]]
    error_message = "tag:ci-shop has a network grant beyond its own server."
  }
  assert {
    condition     = [for r in jsondecode(tailscale_acl.this.acl).ssh : r.dst if r.src == ["tag:ci-shop"]] == [["tag:server-prod-1"]]
    error_message = "tag:ci-shop has an SSH rule beyond its own server."
  }
  assert {
    condition     = alltrue([for tag, owners in jsondecode(tailscale_acl.this.acl).tagOwners : alltrue([for o in owners : contains(["autogroup:admin", "tag:slipway-infra"], o)])])
    error_message = "A device tag owns another tag, so a node could claim it."
  }
  assert {
    condition     = alltrue([for r in jsondecode(tailscale_acl.this.acl).ssh : !contains(r.users, "root") if startswith(r.src[0], "tag:")])
    error_message = "A tagged CI node may log in as root."
  }
}

run "each_identity_trusts_one_repo_on_main_inside_a_slipway_workflow" {
  command = plan

  assert {
    condition     = tailscale_federated_identity.ci["shop"].subject == "repo:acme@11/shop@22:ref:refs/heads/main"
    error_message = "The shop identity trusts another subject."
  }
  assert {
    condition     = tailscale_federated_identity.ci["shop"].tags == toset(["tag:ci-shop"])
    error_message = "The shop identity can mint a tag other than tag:ci-shop."
  }
  assert {
    condition     = tailscale_federated_identity.ci["shop"].custom_claim_rules.job_workflow_ref == "acme/slipway/.github/workflows/*@*"
    error_message = "The shop identity accepts workflows from outside Slipway."
  }
}

run "rejects_a_wildcard_repo" {
  command = plan
  variables {
    ci_apps = { shop = { repo = "acme@11/*", servers = ["prod-1"] } }
  }
  expect_failures = [var.ci_apps]
}

run "rejects_a_wildcard_owner" {
  command = plan
  variables {
    ci_apps = { shop = { repo = "*/shop@22", servers = ["prod-1"] } }
  }
  expect_failures = [var.ci_apps]
}

run "rejects_a_name_without_its_immutable_id" {
  command = plan
  variables {
    ci_apps = { shop = { repo = "acme/shop", servers = ["prod-1"] } }
  }
  expect_failures = [var.ci_apps]
}

run "rejects_a_subject_suffix_smuggled_into_repo" {
  command = plan
  variables {
    ci_apps = { shop = { repo = "acme@11/shop@22:pull_request", servers = ["prod-1"] } }
  }
  expect_failures = [var.ci_apps]
}

run "rejects_a_server_that_does_not_exist" {
  command = plan
  variables {
    ci_apps = { shop = { repo = "acme@11/shop@22", servers = ["prod-9"] } }
  }
  expect_failures = [var.ci_apps]
}

run "rejects_a_wildcard_slipway_repo" {
  command = plan
  variables {
    slipway_repo = "acme/*"
  }
  expect_failures = [var.slipway_repo]
}
