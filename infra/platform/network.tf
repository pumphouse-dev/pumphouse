locals {
  private_addresses = ["10.0.0.0/8", "100.64.0.0/10", "169.254.0.0/16", "172.16.0.0/12", "192.168.0.0/16", "34.118.224.0/20"]

  # Autopilot answers DNS from a cache on each node, at this address.
  to_dns = {
    to    = [{ ipBlock = { cidr = "169.254.20.10/32" } }]
    ports = [{ port = 53, protocol = "UDP" }, { port = 53, protocol = "TCP" }]
  }
  to_metadata = [
    { to = [{ ipBlock = { cidr = "169.254.169.252/32" } }], ports = [{ port = 988, protocol = "TCP" }, { port = 987, protocol = "TCP" }] },
    { to = [{ ipBlock = { cidr = "169.254.169.254/32" } }], ports = [{ port = 80, protocol = "TCP" }] },
  ]
  public = [{ ipBlock = { cidr = "0.0.0.0/0", except = local.private_addresses } }]
  https  = [{ port = 443, protocol = "TCP" }]

  pods = {
    for name, namespace in { app = "app", caddy = "edge", cloudflared = "edge", controller = "controller", proxy = "egress" } :
    name => {
      namespaceSelector = { matchLabels = { "kubernetes.io/metadata.name" = namespace } }
      podSelector       = { matchLabels = { app = name } }
    }
  }
  runners = {
    namespaceSelector = { matchLabels = { "kubernetes.io/metadata.name" = "runs" } }
    podSelector       = { matchLabels = { role = "runner" } }
  }

  rules = {
    cloudflared = {
      namespace = "edge", selector = { app = "cloudflared" }
      ingress   = []
      egress = [
        local.to_dns,
        { to = [local.pods.caddy], ports = [{ port = 8080, protocol = "TCP" }] },
        { to = local.public, ports = [{ port = 443, protocol = "TCP" }, { port = 7844, protocol = "TCP" }, { port = 7844, protocol = "UDP" }] },
      ]
    }
    caddy = {
      namespace = "edge", selector = { app = "caddy" }
      ingress   = [{ from = [local.pods.cloudflared], ports = [{ port = 8080, protocol = "TCP" }] }]
      egress = [
        local.to_dns,
        { to = [local.pods.app], ports = [{ port = 4000, protocol = "TCP" }] },
        { to = [{ namespaceSelector = { matchLabels = { managed-by = "pumphouse" } } }], ports = [{ port = 8080, protocol = "TCP" }] },
      ]
    }
    app = {
      namespace = "app", selector = { app = "app" }
      ingress = [
        { from = [local.pods.caddy], ports = [{ port = 4000, protocol = "TCP" }] },
        { from = [local.pods.controller, local.runners], ports = [{ port = 4001, protocol = "TCP" }] },
      ]
      egress = concat([local.to_dns, { to = local.public, ports = local.https }], local.to_metadata)
    }
    controller = {
      namespace = "controller", selector = { app = "controller" }
      ingress   = []
      egress = concat([
        local.to_dns,
        { to = local.public, ports = local.https },
        { to = [local.pods.app], ports = [{ port = 4001, protocol = "TCP" }] },
        # The cluster's API answers on this private address.
        { to = [{ ipBlock = { cidr = "${google_container_cluster.main.private_cluster_config[0].private_endpoint}/32" } }], ports = local.https },
      ], local.to_metadata)
    }
    # The controller adds a rule for each run that joins one runner to its own sandbox.
    runners = {
      namespace = "runs", selector = { role = "runner" }
      ingress   = []
      egress = concat([
        local.to_dns,
        { to = local.public, ports = local.https },
        { to = [local.pods.app], ports = [{ port = 4001, protocol = "TCP" }] },
      ], local.to_metadata)
    }
    sandboxes = {
      namespace = "runs", selector = { role = "sandbox" }
      ingress   = []
      egress    = [{ to = [local.pods.proxy], ports = [{ port = 3128, protocol = "TCP" }] }]
    }
    proxy = {
      namespace = "egress", selector = { app = "proxy" }
      ingress = [{
        from = [
          { namespaceSelector = { matchLabels = { "kubernetes.io/metadata.name" = "runs" } }, podSelector = { matchLabels = { role = "sandbox" } } },
          { namespaceSelector = { matchLabels = { managed-by = "pumphouse" } } },
        ]
        ports = [{ port = 3128, protocol = "TCP" }]
      }]
      egress = [local.to_dns, { to = local.public, ports = local.https }]
    }
  }
}

resource "kubernetes_manifest" "deny_all" {
  for_each = kubernetes_namespace_v1.all
  manifest = {
    apiVersion = "networking.k8s.io/v1"
    kind       = "NetworkPolicy"
    metadata   = { name = "deny-all", namespace = each.value.metadata[0].name }
    spec       = { podSelector = {}, policyTypes = ["Ingress", "Egress"] }
  }
}

resource "kubernetes_manifest" "rules" {
  for_each = local.rules
  manifest = {
    apiVersion = "networking.k8s.io/v1"
    kind       = "NetworkPolicy"
    metadata   = { name = each.key, namespace = kubernetes_namespace_v1.all[each.value.namespace].metadata[0].name }
    spec = merge(
      { podSelector = { matchLabels = each.value.selector }, policyTypes = ["Ingress", "Egress"], egress = each.value.egress },
      length(each.value.ingress) == 0 ? {} : { ingress = each.value.ingress },
    )
  }
}
