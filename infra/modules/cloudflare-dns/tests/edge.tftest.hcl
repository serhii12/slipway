# Runs with: tofu test (no Cloudflare account needed).
mock_provider "cloudflare" {}

variables {
  zone_id = "0123456789abcdef0123456789abcdef"
  records = {
    "app.example.com"   = "192.0.2.10"
    "other.example.com" = "192.0.2.20"
  }
}

run "the_defaults_protect_the_zone" {
  command = plan

  assert {
    condition     = { for name, r in cloudflare_dns_record.app : name => "${r.type} ${r.content} ${r.proxied}" } == { "app.example.com" = "A 192.0.2.10 true", "other.example.com" = "A 192.0.2.20 true" }
    error_message = "A record is missing, points elsewhere or skips the Cloudflare proxy, which shows the server address."
  }
  assert {
    condition     = cloudflare_zone_setting.ssl.setting_id == "ssl" && cloudflare_zone_setting.ssl.value == "strict"
    error_message = "Cloudflare does not check the certificate of the origin."
  }
  assert {
    condition     = cloudflare_zone_setting.always_use_https.setting_id == "always_use_https" && cloudflare_zone_setting.always_use_https.value == "on"
    error_message = "The zone serves plain HTTP."
  }
  assert {
    condition     = cloudflare_zone_setting.min_tls_version.setting_id == "min_tls_version" && cloudflare_zone_setting.min_tls_version.value == "1.2"
    error_message = "The zone accepts a TLS version older than 1.2."
  }
  assert {
    condition = (
      cloudflare_ruleset.waf_managed.kind == "zone" &&
      cloudflare_ruleset.waf_managed.phase == "http_request_firewall_managed" &&
      [for r in cloudflare_ruleset.waf_managed.rules : "${r.action} ${r.action_parameters.id} ${r.expression}"] == ["execute 77454fe2d30c4220b5701f6fdfb893ba true"]
    )
    error_message = "The Cloudflare Free Managed Ruleset does not run on every request."
  }
  assert {
    condition = (
      length(cloudflare_ruleset.rate_limit) == 1 &&
      cloudflare_ruleset.rate_limit[0].kind == "zone" &&
      cloudflare_ruleset.rate_limit[0].phase == "http_ratelimit" &&
      [for r in cloudflare_ruleset.rate_limit[0].rules : "${r.action} ${r.expression}"] == ["block starts_with(http.request.uri.path, \"/\")"]
    )
    error_message = "The rate limit does not block on every path."
  }
  # The Free plan refuses any other period or timeout, so a new default would break those zones.
  assert {
    condition = (
      toset(cloudflare_ruleset.rate_limit[0].rules[0].ratelimit.characteristics) == toset(["cf.colo.id", "ip.src"]) &&
      cloudflare_ruleset.rate_limit[0].rules[0].ratelimit.period == 10 &&
      cloudflare_ruleset.rate_limit[0].rules[0].ratelimit.requests_per_period == 300 &&
      cloudflare_ruleset.rate_limit[0].rules[0].ratelimit.mitigation_timeout == 10
    )
    error_message = "The default rate limit is not 300 requests in 10 seconds per visitor IP."
  }
  assert {
    condition     = length(cloudflare_authenticated_origin_pulls_certificate.zone) == 0 && length(cloudflare_authenticated_origin_pulls_settings.zone) == 0
    error_message = "Origin pulls are on without a certificate."
  }
}

run "full_runs_the_managed_ruleset_of_the_paid_plans" {
  command = plan
  variables {
    waf_managed_ruleset = "full"
  }

  assert {
    condition     = [for r in cloudflare_ruleset.waf_managed.rules : "${r.action} ${r.action_parameters.id} ${r.expression}"] == ["execute efb7b8c949ac4650a09736fc376e9aee true"]
    error_message = "full does not run the Cloudflare Managed Ruleset on every request."
  }
}

run "rejects_an_unknown_waf_ruleset" {
  command = plan
  variables {
    waf_managed_ruleset = "off"
  }
  expect_failures = [var.waf_managed_ruleset]
}

run "the_rate_limit_covers_each_path" {
  command = plan
  variables {
    rate_limit = { paths = ["/api/", "/login"] }
  }

  assert {
    condition     = cloudflare_ruleset.rate_limit[0].rules[0].expression == "starts_with(http.request.uri.path, \"/api/\") or starts_with(http.request.uri.path, \"/login\")"
    error_message = "The rate limit misses one of the paths."
  }
}

run "null_removes_the_rate_limit_alone" {
  command = plan
  variables {
    rate_limit = null
  }

  assert {
    condition     = length(cloudflare_ruleset.rate_limit) == 0 && length(cloudflare_ruleset.waf_managed.rules) == 1
    error_message = "A null rate_limit must remove that ruleset and keep the WAF."
  }
}

run "an_origin_pull_certificate_turns_origin_pulls_on" {
  command = plan
  variables {
    origin_pull_certificate = { certificate = "test certificate", private_key = "test key" }
  }

  assert {
    condition = (
      length(cloudflare_authenticated_origin_pulls_certificate.zone) == 1 &&
      nonsensitive(cloudflare_authenticated_origin_pulls_certificate.zone[0].certificate == "test certificate") &&
      nonsensitive(cloudflare_authenticated_origin_pulls_certificate.zone[0].private_key == "test key")
    )
    error_message = "Cloudflare does not get the client certificate and key."
  }
  assert {
    condition     = length(cloudflare_authenticated_origin_pulls_settings.zone) == 1 && cloudflare_authenticated_origin_pulls_settings.zone[0].enabled
    error_message = "Cloudflare has the certificate but does not present it to the origin."
  }
}
