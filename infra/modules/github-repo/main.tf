terraform {
  required_version = ">= 1.10"
  required_providers {
    github = { source = "integrations/github", version = "~> 6.13" }
  }
}

# A push to the default branch deploys, so the branch takes only reviewed,
# green pull requests and nobody can rewrite its history.
resource "github_repository_ruleset" "default_branch" {
  for_each = var.repositories

  name        = "default-branch"
  repository  = each.key
  target      = "branch"
  enforcement = "active"

  conditions {
    ref_name {
      include = ["~DEFAULT_BRANCH"]
      exclude = []
    }
  }

  rules {
    deletion                = true
    non_fast_forward        = true
    required_linear_history = true

    pull_request {
      required_approving_review_count   = each.value.required_approvals
      dismiss_stale_reviews_on_push     = true
      require_code_owner_review         = each.value.required_approvals > 0
      required_review_thread_resolution = true
    }

    # The provider refuses this block without at least one check.
    dynamic "required_status_checks" {
      for_each = length(each.value.required_checks) > 0 ? [each.value.required_checks] : []
      content {
        strict_required_status_checks_policy = true

        dynamic "required_check" {
          for_each = required_status_checks.value
          content {
            context = required_check.value
          }
        }
      }
    }
  }
}
