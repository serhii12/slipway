# Retires app blog and keeps app shop. An assert cannot see whether a plan
# forgets or deletes, so tests/retire.sh reads the plan of the second run.
mock_provider "cloudflare" {}

run "two_apps" {
  module {
    source = "./tests/apps"
  }
  variables {
    apps = ["blog", "shop"]
  }
}

run "retire_one_app" {
  command = plan
  module {
    source = "./tests/apps"
  }
  variables {
    apps = ["shop"]
  }

  assert {
    condition     = output.buckets == ["acme-prod-backups-shop"]
    error_message = "The plan without app blog does not keep exactly the bucket of app shop."
  }
}
