resource "kubernetes_deployment_v1" "controller" {
  # Autopilot adds these to every pod, and Terraform would take them away again.
  lifecycle {
    ignore_changes = [
      spec[0].template[0].metadata[0].annotations["autopilot.gke.io/selector-toleration"],
      spec[0].template[0].spec[0].toleration,
    ]
  }
  metadata {
    name      = "controller"
    namespace = kubernetes_namespace_v1.all["controller"].metadata[0].name
  }
  spec {
    replicas = 1
    # Two controllers at once would only repeat each other's work, but one is easier to follow.
    strategy { type = "Recreate" }
    selector { match_labels = { app = "controller" } }
    template {
      metadata { labels = { app = "controller" } }
      spec {
        service_account_name             = kubernetes_service_account_v1.all["controller"].metadata[0].name
        automount_service_account_token  = true
        enable_service_links             = false
        termination_grace_period_seconds = 10
        node_selector                    = { "cloud.google.com/gke-spot" = "true" }
        security_context {
          run_as_non_root = true
          run_as_user     = 10001
          fs_group        = 10001
          seccomp_profile { type = "RuntimeDefault" }
        }
        container {
          name  = "controller"
          image = var.images.controller
          env {
            name = "CONTROLLER_CONFIG"
            value = jsonencode({
              domain                = local.installation.domain
              google_project        = local.project
              google_project_number = tostring(data.google_project.this.number)
              region                = local.region
              identity_pool         = local.data.ci_pool
              proxy_address         = kubernetes_service_v1.proxy.spec[0].cluster_ip
              sandbox_image         = var.images.sandbox
              runner_image          = var.images.runner
            })
          }
          security_context {
            allow_privilege_escalation = false
            run_as_non_root            = true
            read_only_root_filesystem  = true
            capabilities { drop = ["ALL"] }
          }
          resources {
            requests = { cpu = "50m", memory = "256Mi", ephemeral-storage = "100Mi" }
            limits   = { memory = "256Mi", ephemeral-storage = "100Mi" }
          }
          volume_mount {
            name       = "app-token"
            mount_path = "/var/run/secrets/pumphouse"
            read_only  = true
          }
          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }
        }
        # This token is accepted only by the app, and the cluster's API refuses it.
        volume {
          name = "app-token"
          projected {
            sources {
              service_account_token {
                audience           = "pumphouse-app"
                expiration_seconds = 3600
                path               = "app-token"
              }
            }
          }
        }
        volume {
          name = "tmp"
          empty_dir {}
        }
      }
    }
  }
  depends_on = [
    google_project_iam_member.controller,
    kubernetes_cluster_role_binding_v1.controller,
    kubernetes_config_map_v1.routes,
    kubernetes_manifest.controller_limits_binding,
    kubernetes_manifest.rules,
    kubernetes_role_binding_v1.controller,
  ]
}
