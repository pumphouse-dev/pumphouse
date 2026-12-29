# The tunnel token reaches cloudflared as a file, through cloudflared's own identity.
resource "kubernetes_manifest" "tunnel_token" {
  manifest = {
    apiVersion = "secrets-store.csi.x-k8s.io/v1"
    kind       = "SecretProviderClass"
    metadata   = { name = "tunnel-token", namespace = kubernetes_namespace_v1.all["edge"].metadata[0].name }
    spec = {
      provider = "gke"
      parameters = {
        secrets = yamlencode([{
          resourceName = "projects/${data.google_project.this.number}/secrets/tunnel-token/versions/latest"
          path         = "tunnel-token"
        }])
      }
    }
  }
}

resource "kubernetes_deployment_v1" "cloudflared" {
  # Autopilot adds these to every pod, and Terraform would take them away again.
  lifecycle {
    ignore_changes = [
      spec[0].template[0].metadata[0].annotations["autopilot.gke.io/selector-toleration"],
      spec[0].template[0].spec[0].toleration,
    ]
  }
  metadata {
    name      = "cloudflared"
    namespace = kubernetes_namespace_v1.all["edge"].metadata[0].name
  }
  spec {
    replicas = 1
    selector { match_labels = { app = "cloudflared" } }
    template {
      metadata { labels = { app = "cloudflared" } }
      spec {
        service_account_name             = kubernetes_service_account_v1.all["cloudflared"].metadata[0].name
        automount_service_account_token  = false
        enable_service_links             = false
        termination_grace_period_seconds = 30
        security_context {
          run_as_non_root = true
          run_as_user     = 65532
          fs_group        = 65532
          seccomp_profile { type = "RuntimeDefault" }
        }
        container {
          name  = "cloudflared"
          image = "cloudflare/cloudflared:2026.12.2@sha256:1984c699f48667554b8249e4f4953bf3d217ec20a9f6974a3770fb79712087e4"
          args  = ["tunnel", "--no-autoupdate", "--metrics", "0.0.0.0:2000", "run", "--token-file", "/secrets/tunnel-token"]
          security_context {
            allow_privilege_escalation = false
            run_as_non_root            = true
            read_only_root_filesystem  = true
            capabilities { drop = ["ALL"] }
          }
          readiness_probe {
            http_get {
              path = "/ready"
              port = 2000
            }
            period_seconds = 5
          }
          resources {
            requests = { cpu = "50m", memory = "128Mi", ephemeral-storage = "50Mi" }
            limits   = { memory = "128Mi", ephemeral-storage = "50Mi" }
          }
          volume_mount {
            name       = "token"
            mount_path = "/secrets"
            read_only  = true
          }
        }
        volume {
          name = "token"
          csi {
            driver            = "secrets-store-gke.csi.k8s.io"
            read_only         = true
            volume_attributes = { secretProviderClass = kubernetes_manifest.tunnel_token.manifest.metadata.name }
          }
        }
      }
    }
  }
  depends_on = [google_secret_manager_secret_iam_member.readers, kubernetes_manifest.rules]
}

# The controller replaces this table as projects and previews come and go.
resource "kubernetes_config_map_v1" "routes" {
  metadata {
    name      = "routes"
    namespace = kubernetes_namespace_v1.all["edge"].metadata[0].name
  }
  data = { "caddy.json" = jsonencode({ admin = { disabled = true } }) }
  lifecycle { ignore_changes = [data, metadata[0].annotations, metadata[0].labels] }
}

resource "kubernetes_deployment_v1" "caddy" {
  # Autopilot adds these to every pod, and Terraform would take them away again.
  lifecycle {
    ignore_changes = [
      spec[0].template[0].metadata[0].annotations["autopilot.gke.io/selector-toleration"],
      spec[0].template[0].spec[0].toleration,
    ]
  }
  metadata {
    name      = "caddy"
    namespace = kubernetes_namespace_v1.all["edge"].metadata[0].name
  }
  spec {
    replicas = 1
    selector { match_labels = { app = "caddy" } }
    template {
      metadata { labels = { app = "caddy" } }
      spec {
        service_account_name             = kubernetes_service_account_v1.all["caddy"].metadata[0].name
        automount_service_account_token  = false
        enable_service_links             = false
        termination_grace_period_seconds = 10
        security_context {
          run_as_non_root = true
          run_as_user     = 10001
          seccomp_profile { type = "RuntimeDefault" }
        }
        container {
          name    = "caddy"
          image   = "caddy:2.11.9-alpine@sha256:003a97808e781aa9f7e75cc2f43d34d461099031faf5e20faefb9f61126836f0"
          command = ["caddy", "run", "--config", "/etc/pumphouse/caddy.json", "--watch"]
          env {
            name  = "XDG_CONFIG_HOME"
            value = "/tmp"
          }
          env {
            name  = "XDG_DATA_HOME"
            value = "/tmp"
          }
          security_context {
            allow_privilege_escalation = false
            run_as_non_root            = true
            read_only_root_filesystem  = true
            # The image's program will not start without this one, although it never uses it.
            capabilities {
              drop = ["ALL"]
              add  = ["NET_BIND_SERVICE"]
            }
          }
          resources {
            requests = { cpu = "50m", memory = "128Mi", ephemeral-storage = "50Mi" }
            limits   = { memory = "128Mi", ephemeral-storage = "50Mi" }
          }
          volume_mount {
            name       = "routes"
            mount_path = "/etc/pumphouse"
            read_only  = true
          }
          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }
        }
        volume {
          name = "routes"
          config_map { name = kubernetes_config_map_v1.routes.metadata[0].name }
        }
        volume {
          name = "tmp"
          empty_dir {}
        }
      }
    }
  }
  depends_on = [kubernetes_manifest.rules]
}

resource "kubernetes_service_v1" "caddy" {
  metadata {
    name      = "caddy"
    namespace = kubernetes_namespace_v1.all["edge"].metadata[0].name
  }
  spec {
    selector = { app = "caddy" }
    port { port = 8080 }
  }
}
