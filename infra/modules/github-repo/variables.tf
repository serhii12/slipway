variable "repositories" {
  description = "Repository name to its ruleset settings. A solo owner cannot approve their own pull request, so 0 approvals is allowed."
  type = map(object({
    required_checks    = list(string)
    required_approvals = optional(number, 0)
  }))
}
