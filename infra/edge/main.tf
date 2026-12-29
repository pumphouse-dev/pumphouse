variable "installation" {
  description = "The path of installation.yaml."
  type        = string
}

variable "worker_script" {
  description = "The path of the built Worker."
  type        = string
}

locals {
  installation = yamldecode(file(var.installation))
  domain       = local.installation.domain
  account_id   = local.installation.cloudflare.account_id
  zone_id      = local.installation.cloudflare.zone_id
}

resource "random_password" "worker_secret" {
  length  = 48
  special = false
}

# `make offline` and `make online` change the value in this namespace. Terraform never does.
resource "cloudflare_workers_kv_namespace" "settings" {
  account_id = local.account_id
  title      = "pumphouse-settings"
}

resource "cloudflare_workers_script" "front_door" {
  account_id         = local.account_id
  script_name        = "pumphouse"
  main_module        = "worker.js"
  content            = file(var.worker_script)
  compatibility_date = "2026-12-01"
  bindings = [
    { name = "DOMAIN", type = "plain_text", text = local.domain },
    { name = "SETTINGS", type = "kv_namespace", namespace_id = cloudflare_workers_kv_namespace.settings.id },
    { name = "WORKER_SECRET", type = "secret_text", text = random_password.worker_secret.result },
  ]
}

# The provider cannot make a route fail closed, so `make up` does it through the API.
resource "cloudflare_workers_route" "all" {
  for_each = { bare = "${local.domain}/*", wildcard = "*.${local.domain}/*" }
  zone_id  = local.zone_id
  pattern  = each.value
  script   = cloudflare_workers_script.front_door.script_name
}

resource "cloudflare_zero_trust_tunnel_cloudflared" "cluster" {
  account_id = local.account_id
  name       = "pumphouse"
  config_src = "cloudflare"
}

resource "cloudflare_zero_trust_tunnel_cloudflared_config" "cluster" {
  account_id = local.account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.cluster.id
  config     = { ingress = [{ service = "http://caddy.edge.svc.cluster.local:8080" }] }
}

data "cloudflare_zero_trust_tunnel_cloudflared_token" "cluster" {
  account_id = local.account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.cluster.id
}

# The records come after the routes, so no request ever reaches the tunnel without the Worker.
resource "cloudflare_dns_record" "all" {
  for_each   = toset([local.domain, "*.${local.domain}"])
  zone_id    = local.zone_id
  name       = each.value
  type       = "CNAME"
  content    = "${cloudflare_zero_trust_tunnel_cloudflared.cluster.id}.cfargotunnel.com"
  proxied    = true
  ttl        = 1
  depends_on = [cloudflare_workers_route.all]
}

resource "cloudflare_turnstile_widget" "captcha" {
  account_id = local.account_id
  name       = "pumphouse"
  domains    = ["app.${local.domain}"]
  mode       = "managed"
}

output "settings_namespace" {
  value = cloudflare_workers_kv_namespace.settings.id
}

output "turnstile_site_key" {
  value = cloudflare_turnstile_widget.captcha.sitekey
}

output "turnstile_secret" {
  value     = cloudflare_turnstile_widget.captcha.secret
  sensitive = true
}

output "worker_secret" {
  value     = random_password.worker_secret.result
  sensitive = true
}

output "tunnel_token" {
  value     = data.cloudflare_zero_trust_tunnel_cloudflared_token.cluster.token
  sensitive = true
}
