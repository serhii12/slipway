# Runs with: tofu test (no GitHub account needed).
mock_provider "github" {}

variables {
  repositories = {
    checked   = { required_checks = ["go", "web"] }
    unchecked = { required_checks = [] }
  }
}

run "the_status_check_rule_exists_only_with_a_check" {
  command = plan

  assert {
    condition     = toset([for c in github_repository_ruleset.default_branch["checked"].rules[0].required_status_checks[0].required_check : c.context]) == toset(["go", "web"])
    error_message = "The ruleset does not require the checks."
  }
  assert {
    condition     = length(github_repository_ruleset.default_branch["unchecked"].rules[0].required_status_checks) == 0
    error_message = "The ruleset has a status check rule without a check, which the provider refuses."
  }
}
