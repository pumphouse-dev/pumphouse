resource "kubernetes_namespace_v1" "all" {
  for_each = toset(["app", "controller", "edge", "egress", "runs"])
  metadata {
    name = each.value
    labels = merge(
      { "pod-security.kubernetes.io/enforce" = each.value == "edge" ? "baseline" : "restricted" },
      each.value == "runs" ? { "proxy-client" = "yes" } : {},
    )
  }
}

resource "kubernetes_service_account_v1" "all" {
  for_each = { app = "app", caddy = "edge", cloudflared = "edge", controller = "controller", proxy = "egress", runner = "runs" }
  metadata {
    name      = each.key
    namespace = kubernetes_namespace_v1.all[each.value].metadata[0].name
  }
  automount_service_account_token = false
}
