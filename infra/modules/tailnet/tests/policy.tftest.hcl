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
    condition     = [for g in jsondecode(tailscale_acl.this.acl).grants : [g.dst, g.ip] if contains(g.src, "tag:ci-shop")] == [[["tag:server-prod-1"], ["tcp:22"]]]
    error_message = "tag:ci-shop has a network grant beyond port 22 of its own server."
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

run "a_self_hosted_infisical_is_reachable_on_443_only_and_hosts_no_app" {
  command = plan
  variables {
    servers          = ["prod-1", "prod-2", "secrets-1"]
    infisical_server = "secrets-1"
  }

  assert {
    condition     = [for g in jsondecode(tailscale_acl.this.acl).grants : [g.dst, g.ip] if contains(g.src, "tag:ci-shop")] == [[["tag:server-secrets-1"], ["tcp:443"]], [["tag:server-prod-1"], ["tcp:22"]]]
    error_message = "tag:ci-shop reaches more than port 22 of its server and port 443 of the Infisical server."
  }
  assert {
    condition     = [for g in jsondecode(tailscale_acl.this.acl).grants : [g.dst, g.ip] if contains(g.src, "tag:ci-infra-plan")] == [[["tag:server-secrets-1"], ["tcp:443"]]]
    error_message = "The infra plan runner reaches more than port 443 of the Infisical server."
  }
  assert {
    condition     = length([for r in jsondecode(tailscale_acl.this.acl).ssh : r if contains(r.dst, "tag:server-secrets-1")]) == 0
    error_message = "An SSH rule names the Infisical server's own tag, so a CI node may log in there."
  }
}

run "rejects_an_app_on_the_infisical_server" {
  command = plan
  variables {
    servers          = ["prod-1", "prod-2", "secrets-1"]
    infisical_server = "secrets-1"
    ci_apps          = { shop = { repo = "acme@11/shop@22", servers = ["secrets-1"] } }
  }
  expect_failures = [var.ci_apps]
}

run "rejects_an_infisical_server_that_does_not_exist" {
  command = plan
  variables {
    infisical_server = "secrets-9"
  }
  expect_failures = [var.infisical_server]
}

run "no_server_reaches_the_self_hosted_infisical" {
  command = plan
  variables {
    servers          = ["prod-1", "prod-2", "secrets-1"]
    infisical_server = "secrets-1"
  }

  assert {
    condition     = alltrue([for g in jsondecode(tailscale_acl.this.acl).grants : !anytrue([for s in g.src : startswith(s, "tag:server")])])
    error_message = "A server tag is the source of a grant."
  }
  assert {
    condition     = contains([for t in jsondecode(tailscale_acl.this.acl).tests : t.deny if t.src == "tag:server"], ["tag:server-secrets-1:443"])
    error_message = "No policy test denies servers port 443 of the Infisical server."
  }
}

run "the_policy_still_builds_without_apps" {
  command = plan
  variables {
    servers          = ["prod-1", "prod-2", "secrets-1"]
    infisical_server = "secrets-1"
    ci_apps          = {}
  }

  assert {
    condition     = length(tailscale_federated_identity.ci) == 0 && length(jsondecode(tailscale_acl.this.acl).sshTests) == 0
    error_message = "An identity or an SSH test is left without an app."
  }
  assert {
    condition     = [for t in jsondecode(tailscale_acl.this.acl).tests : t.src] == ["tag:agent", "tag:ci-infra", "tag:ci-infra-plan", "tag:server"]
    error_message = "The policy tests do not cover the agent, the infra runners and the servers."
  }
}

run "rejects_one_repo_for_two_apps" {
  command = plan
  variables {
    ci_apps = {
      shop = { repo = "acme@11/shop@22", servers = ["prod-1"] }
      blog = { repo = "acme@11/shop@22", servers = ["prod-2"] }
    }
  }
  expect_failures = [var.ci_apps]
}

run "rejects_one_repo_for_two_apps_under_a_new_name" {
  command = plan
  variables {
    ci_apps = {
      shop = { repo = "acme@11/shop@22", servers = ["prod-1"] }
      blog = { repo = "acme@11/renamed-shop@22", servers = ["prod-2"] }
    }
  }
  expect_failures = [var.ci_apps]
}

run "rejects_the_repo_of_a_cut_off_app_for_a_second_app" {
  command = plan
  variables {
    ci_apps = {
      shop = { repo = "acme@11/shop@22", servers = ["prod-1"] }
      blog = { repo = "acme@11/shop@22", servers = ["prod-2"], ci_enabled = false }
    }
  }
  expect_failures = [var.ci_apps]
}

run "a_cut_off_app_gets_no_identity_and_no_access" {
  command = plan
  variables {
    ci_apps = {
      shop = { repo = "acme@11/shop@22", servers = ["prod-1"] }
      blog = { repo = "acme@11/blog@33", servers = ["prod-2"], ci_enabled = false }
    }
  }

  assert {
    condition     = keys(tailscale_federated_identity.ci) == ["shop"]
    error_message = "A cut-off app still has an identity."
  }
  assert {
    condition     = !strcontains(tailscale_acl.this.acl, "tag:ci-blog")
    error_message = "The tailnet policy still names the tag of a cut-off app."
  }
}

run "rejects_an_app_name_that_ends_like_a_postgres_role" {
  command = plan
  variables {
    ci_apps = { shop-owner = { repo = "acme@11/shop@22", servers = ["prod-1"] } }
  }
  expect_failures = [var.ci_apps]
}

run "rejects_an_app_that_would_get_the_infra_runner_tag" {
  command = plan
  variables {
    ci_apps = { infra = { repo = "acme@11/shop@22", servers = ["prod-1"] } }
  }
  expect_failures = [var.ci_apps]
}

run "rejects_an_app_that_would_get_a_servers_tag" {
  command = plan
  variables {
    ci_tag_prefix = "tag:server-"
    ci_apps       = { prod-1 = { repo = "acme@11/shop@22", servers = ["prod-1"] } }
  }
  expect_failures = [var.ci_apps]
}

run "rejects_one_tag_for_two_roles" {
  command = plan
  variables {
    dev_tag = "tag:agent"
  }
  expect_failures = [var.servers]
}

run "rejects_a_tag_without_the_tag_prefix" {
  command = plan
  variables {
    infra_tag         = "slipway-infra"
    server_tag        = "server"
    ci_tag_prefix     = "ci-"
    agent_tag         = "agent"
    dev_tag           = "dev"
    infra_ci_tag      = "ci-infra"
    infra_plan_ci_tag = "ci-infra-plan"
  }
  expect_failures = [var.infra_tag, var.server_tag, var.ci_tag_prefix, var.agent_tag, var.dev_tag, var.infra_ci_tag, var.infra_plan_ci_tag]
}
