resource "kubernetes_config_map_v1" "approved_hosts" {
  metadata {
    name      = "approved-hosts"
    namespace = kubernetes_namespace_v1.all["egress"].metadata[0].name
  }
  data = { approved_hosts = "${join("\n", local.installation.approved_hosts)}\n" }
}

resource "kubernetes_service_v1" "proxy" {
  metadata {
    name      = "proxy"
    namespace = kubernetes_namespace_v1.all["egress"].metadata[0].name
  }
  spec {
    selector = { app = "proxy" }
    port { port = 3128 }
  }
}

resource "kubernetes_deployment_v1" "proxy" {
  # Autopilot adds these to every pod, and Terraform would take them away again.
  lifecycle {
    ignore_changes = [
      spec[0].template[0].metadata[0].annotations["autopilot.gke.io/selector-toleration"],
      spec[0].template[0].spec[0].toleration,
    ]
  }
  metadata {
    name      = "proxy"
    namespace = kubernetes_namespace_v1.all["egress"].metadata[0].name
  }
  spec {
    replicas = 1
    selector { match_labels = { app = "proxy" } }
    template {
      metadata {
        labels = { app = "proxy" }
        # Squid reads the list only when it starts, so a new list needs a new pod.
        annotations = { approved-hosts = sha256(kubernetes_config_map_v1.approved_hosts.data.approved_hosts) }
      }
      spec {
        service_account_name             = kubernetes_service_account_v1.all["proxy"].metadata[0].name
        automount_service_account_token  = false
        enable_service_links             = false
        termination_grace_period_seconds = 10
        node_selector                    = { "cloud.google.com/gke-spot" = "true" }
        security_context {
          run_as_non_root = true
          run_as_user     = 31
          seccomp_profile { type = "RuntimeDefault" }
        }
        container {
          name  = "proxy"
          image = var.images.proxy
          port { container_port = 3128 }
          security_context {
            allow_privilege_escalation = false
            run_as_non_root            = true
            capabilities { drop = ["ALL"] }
          }
          readiness_probe {
            tcp_socket { port = 3128 }
            period_seconds = 5
          }
          resources {
            requests = { cpu = "50m", memory = "128Mi", ephemeral-storage = "100Mi" }
            limits   = { memory = "128Mi", ephemeral-storage = "100Mi" }
          }
          volume_mount {
            name       = "approved-hosts"
            mount_path = "/etc/squid/approved"
            read_only  = true
          }
        }
        volume {
          name = "approved-hosts"
          config_map { name = kubernetes_config_map_v1.approved_hosts.metadata[0].name }
        }
      }
    }
  }
  depends_on = [kubernetes_manifest.rules]
}
