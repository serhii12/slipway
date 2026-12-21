terraform {
  required_version = ">= 1.10"
  required_providers {
    cloudflare = { source = "cloudflare/cloudflare", version = "~> 5.30" }
  }
}

# Proxied, so visitors only ever see Cloudflare addresses and the origin
# firewall can allow Cloudflare ranges alone.
resource "cloudflare_dns_record" "app" {
  for_each = var.records

  zone_id = var.zone_id
  name    = each.key
  type    = "A"
  content = each.value
  ttl     = 1
  proxied = true
  comment = "slipway"
}

# Full (strict) makes Cloudflare check the Origin CA certificate that
# kamal-proxy serves, so nobody can sit between Cloudflare and the server.
resource "cloudflare_zone_setting" "ssl" {
  zone_id    = var.zone_id
  setting_id = "ssl"
  value      = "strict"
}

resource "cloudflare_zone_setting" "always_use_https" {
  zone_id    = var.zone_id
  setting_id = "always_use_https"
  value      = "on"
}

resource "cloudflare_zone_setting" "min_tls_version" {
  zone_id    = var.zone_id
  setting_id = "min_tls_version"
  value      = "1.2"
}

locals {
  # Cloudflare publishes these IDs. A zone with the Cloudflare Managed
  # Ruleset does not need the free one, so a zone runs one or the other.
  managed_ruleset_ids = {
    free = "77454fe2d30c4220b5701f6fdfb893ba"
    full = "efb7b8c949ac4650a09736fc376e9aee"
  }
}

resource "cloudflare_ruleset" "waf_managed" {
  zone_id     = var.zone_id
  name        = "slipway managed WAF"
  description = "Managed WAF rules for every request to the zone."
  kind        = "zone"
  phase       = "http_request_firewall_managed"

  rules = [{
    ref         = "slipway_waf_managed"
    description = "Run the ${var.waf_managed_ruleset} Cloudflare managed ruleset"
    expression  = "true"
    action      = "execute"
    action_parameters = {
      id = local.managed_ruleset_ids[var.waf_managed_ruleset]
    }
  }]
}

# Counts per visitor IP in each Cloudflare data center. The app keeps its own
# per-account limits. This rule stops floods before they reach the server.
resource "cloudflare_ruleset" "rate_limit" {
  count = var.rate_limit == null ? 0 : 1

  zone_id     = var.zone_id
  name        = "slipway rate limit"
  description = "Edge rate limit per visitor IP."
  kind        = "zone"
  phase       = "http_ratelimit"

  rules = [{
    ref         = "slipway_rate_limit"
    description = "Block an IP that passes the request threshold"
    # The Free plan allows path fields only, and regex needs Business.
    expression = join(" or ", [for p in var.rate_limit.paths : "starts_with(http.request.uri.path, \"${p}\")"])
    action     = "block"
    ratelimit = {
      characteristics     = ["cf.colo.id", "ip.src"]
      period              = var.rate_limit.period
      requests_per_period = var.rate_limit.requests_per_period
      mitigation_timeout  = var.rate_limit.mitigation_timeout
    }
  }]
}

# Zone-level pulls use our own certificate. The shared global certificate
# proves only that a request came through Cloudflare, from any account.
resource "cloudflare_authenticated_origin_pulls_certificate" "zone" {
  count = nonsensitive(var.origin_pull_certificate != null) ? 1 : 0

  zone_id     = var.zone_id
  certificate = var.origin_pull_certificate.certificate
  private_key = var.origin_pull_certificate.private_key
}

resource "cloudflare_authenticated_origin_pulls_settings" "zone" {
  count = nonsensitive(var.origin_pull_certificate != null) ? 1 : 0

  zone_id = var.zone_id
  enabled = true

  depends_on = [cloudflare_authenticated_origin_pulls_certificate.zone]
}
